import 'dart:convert';

import 'package:drift/drift.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/dates.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/money.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/product_search.dart';
import '../../inventory/domain/stock_models.dart';
import '../domain/transliteration.dart';
import '../domain/voice_intent.dart';
import '../domain/voice_numbers.dart';
import '../domain/voice_settings.dart';
import 'speech_engine.dart';

const kSettingVoice = 'voice_settings';

/// Facts for a spoken/visual answer about one product.
class ProductFacts {
  const ProductFacts({
    required this.product,
    required this.pack,
    required this.stock,
    required this.expiredStock,
    this.nearestExpiry,
    this.mrpPaise,
    this.mrpPackUnits = 1,
    this.needsVerification = false,
  });

  final Product product;
  final PackUnits pack;

  /// Sellable stock (expired batches excluded).
  final int stock;
  final int expiredStock;
  final DateTime? nearestExpiry;

  /// MRP of the batch that would be sold next (FEFO), per [mrpPackUnits].
  final int? mrpPaise;
  final int mrpPackUnits;
  final bool needsVerification;

  String get name => productDisplayName(product);
  String get stockLabel => stock <= 0 ? 'out of stock' : pack.format(stock);
  String get mrpLabel =>
      mrpPaise == null ? 'no MRP yet' : '${formatRupees(mrpPaise!)} per ${pack.levelName(mrpPackUnits)}';
}

class ListRow {
  const ListRow(this.productId, this.title, this.detail);
  final int productId;
  final String title;
  final String detail;
}

/// Reads for voice answers, aliases and vocabulary. Never writes stock.
class VoiceRepository {
  VoiceRepository(this.db, this.products, this.actor, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final ProductRepository products;
  final ActorContext actor;
  final DateTime Function() _clock;

  // ------------------------------------------------------------- settings

  Future<VoiceSettings> settings() async {
    final raw = await db.getSetting(kSettingVoice);
    if (raw == null) return const VoiceSettings();
    try {
      return VoiceSettings.fromJson(jsonDecode(raw) as Map<String, Object?>);
    } catch (_) {
      return const VoiceSettings();
    }
  }

  Future<void> saveSettings(VoiceSettings s) => db.putSetting(kSettingVoice, jsonEncode(s.toJson()));

  // ------------------------------------------------------------- aliases

  Future<Map<String, int>> aliases() async {
    final rows = await db.select(db.voiceAliases).get();
    return {for (final r in rows) r.phrase: r.productId};
  }

  /// Remembers that [heard] means [productId] (dialect / mishearing). The
  /// newest teaching wins. Audited.
  Future<void> learnAlias(String heard, int productId, {String source = 'voice'}) async {
    final phrase = normalizeText(devanagariToLatin(heard));
    if (phrase.isEmpty) return;
    await db.transaction(() async {
      final existing = await (db.select(db.voiceAliases)..where((a) => a.phrase.equals(phrase))).getSingleOrNull();
      if (existing == null) {
        await db.into(db.voiceAliases).insert(VoiceAliasesCompanion.insert(phrase: phrase, productId: productId));
      } else {
        await (db.update(db.voiceAliases)..where((a) => a.id.equals(existing.id))).write(VoiceAliasesCompanion(
          productId: Value(productId),
          hits: Value(existing.hits + 1),
        ));
      }
      await AuditLogger(db, clock: _clock).append(actor, AuditEntryData(
        action: 'voice.alias',
        entity: 'product',
        entityId: '$productId',
        source: source,
        before: existing == null ? null : {'phrase': phrase, 'productId': existing.productId},
        after: {'phrase': phrase, 'productId': productId},
      ));
    });
    AppLog.info('Voice alias "$phrase" -> product $productId');
  }

  Future<List<(String, int)>> aliasesFor(int productId) async {
    final rows = await (db.select(db.voiceAliases)..where((a) => a.productId.equals(productId))).get();
    return [for (final r in rows) (r.phrase, r.hits)];
  }

  // ------------------------------------------------------------- answers

  Future<ProductFacts?> facts(int productId) async {
    final d = await products.detail(productId);
    if (d == null) return null;
    final today = dateOnly(_clock());
    var stock = 0, expired = 0;
    DateTime? nearest;
    BatchStock? next;
    for (final b in d.batches) {
      if (b.qty <= 0) continue;
      if (b.isExpiredOn(today)) {
        expired += b.qty;
        continue;
      }
      stock += b.qty;
      final e = b.batch.expiry;
      if (e != null && (nearest == null || e.isBefore(nearest))) nearest = e;
      next ??= b; // batches come ordered by expiry (FEFO)
    }
    final priced = next ?? (d.batches.isEmpty ? null : d.batches.last);
    return ProductFacts(
      product: d.product,
      pack: d.pack,
      stock: stock,
      expiredStock: expired,
      nearestExpiry: nearest,
      mrpPaise: priced == null || priced.batch.mrpPaise <= 0 ? null : priced.batch.mrpPaise,
      mrpPackUnits: priced?.batch.pricePackUnits ?? 1,
      needsVerification: d.batches.any((b) => b.batch.needsVerification),
    );
  }

  /// Other medicines with the same salt, in stock first.
  Future<List<ListRow>> substitutes(int productId, {int limit = 5}) async {
    final p = await products.product(productId);
    if (p == null || p.compositionNorm.trim().isEmpty) return const [];
    final rows = await db.customSelect(
      'SELECT p.id, p.name, p.strength, COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m '
      'WHERE m.product_id = p.id), 0) AS stock FROM products p '
      'WHERE p.is_active = 1 AND p.id <> ? AND p.composition_norm = ? '
      'ORDER BY stock > 0 DESC, p.sale_count DESC, p.name LIMIT ?',
      variables: [Variable.withInt(productId), Variable.withString(p.compositionNorm), Variable.withInt(limit)],
      readsFrom: {db.products, db.stockMovements},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('id')));
    return [
      for (final r in rows)
        ListRow(
          r.read<int>('id'),
          [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' '),
          r.read<int>('stock') <= 0 ? 'out of stock' : packs[r.read<int>('id')]!.format(r.read<int>('stock')),
        ),
    ];
  }

  /// Below its alert level, or sold before and now out of stock.
  Future<List<ListRow>> lowStock({int limit = 10}) async {
    final rows = await db.customSelect(
      'SELECT * FROM (SELECT p.id, p.name, p.strength, p.low_stock_threshold, p.sale_count, '
      'COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.product_id = p.id), 0) AS stock '
      'FROM products p WHERE p.is_active = 1) '
      'WHERE (low_stock_threshold > 0 AND stock <= low_stock_threshold) OR (stock <= 0 AND sale_count > 0) '
      'ORDER BY stock, sale_count DESC LIMIT ?',
      variables: [Variable.withInt(limit)],
      readsFrom: {db.products, db.stockMovements},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('id')));
    return [
      for (final r in rows)
        ListRow(
          r.read<int>('id'),
          [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' '),
          r.read<int>('stock') <= 0 ? 'out of stock' : '${packs[r.read<int>('id')]!.format(r.read<int>('stock'))} left',
        ),
    ];
  }

  /// Batches in stock that expire within [days] (and already expired), soonest first.
  Future<List<ListRow>> expiring({int days = 90, int limit = 10}) async {
    final until = dateOnly(_clock()).add(Duration(days: days));
    final rows = await db.customSelect(
      'SELECT * FROM (SELECT b.id, b.product_id, b.batch_no, b.expiry, p.name, p.strength, '
      'COALESCE((SELECT SUM(m.qty_delta) FROM stock_movements m WHERE m.batch_id = b.id), 0) AS qty '
      'FROM batches b JOIN products p ON p.id = b.product_id WHERE b.expiry IS NOT NULL AND b.expiry <= ?) '
      'WHERE qty > 0 ORDER BY expiry LIMIT ?',
      variables: [Variable.withDateTime(until), Variable.withInt(limit)],
      readsFrom: {db.batches, db.products, db.stockMovements},
    ).get();
    final packs = await products.packUnitsFor(rows.map((r) => r.read<int>('product_id')));
    final today = dateOnly(_clock());
    return [
      for (final r in rows)
        ListRow(
          r.read<int>('product_id'),
          [r.read<String>('name'), r.read<String>('strength')].where((s) => s.isNotEmpty).join(' '),
          '${r.read<DateTime>('expiry').isBefore(today) ? 'EXPIRED' : 'Exp'} ${formatExpiry(r.read<DateTime>('expiry'))} · '
              'Batch ${r.read<String>('batch_no')} · ${packs[r.read<int>('product_id')]!.format(r.read<int>('qty'))}',
        ),
    ];
  }

  // ------------------------------------------------------------- vocabulary

  /// Words a restricted recogniser may hear: commands, numbers, units and
  /// this shop's product names (and learned aliases).
  Future<List<String>> vocabulary(VoiceLanguage language, ProductSearchIndex index) async {
    final words = <String>{};
    final aliasWords = (await aliases()).keys.expand((k) => k.split(' '));
    final nameWords = {
      for (final e in index.entries)
        for (final t in e.tokens)
          if (t.length > 1 && !RegExp(r'^\d').hasMatch(t)) t,
      ...aliasWords,
    };
    if (language == VoiceLanguage.hindi) {
      words
        ..addAll(commandWordsDevanagari)
        ..addAll(hindiNumberWordsDevanagari)
        ..addAll(nameWords.map(latinToDevanagari).where((w) => w.isNotEmpty));
    }
    words
      ..addAll(commandWordsLatin)
      ..addAll(englishNumberWords)
      ..addAll(hindiNumberWordsLatin)
      ..addAll(nameWords);
    return words.toList();
  }
}
