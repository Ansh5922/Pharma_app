import 'dart:convert';
import 'dart:isolate';

import 'package:uuid/uuid.dart';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/app_database.dart';
import '../../../core/log/app_log.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/data/inventory_service.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/product_search.dart';
import '../../parties/data/party_repository.dart';
import '../../vision/data/vision_services.dart';
import '../../vision/domain/invoice_parser.dart';
import '../../vision/domain/ocr_models.dart';
import '../../voice/data/voice_repository.dart';
import '../../voice/domain/voice_matcher.dart';
import '../domain/invoice_review.dart';

const kSettingInvoiceDraft = 'invoice_review_draft';

/// Below this, a match is not even suggested (the row asks for a medicine).
const kSuggestScore = 0.6;

/// Purchase invoice photo -> review draft -> one purchase.
class InvoiceImporter {
  InvoiceImporter({
    required this.db,
    required this.products,
    required this.inventory,
    required this.voice,
    required this.parties,
    required this.reader,
  });

  final AppDatabase db;
  final ProductRepository products;
  final InventoryService inventory;
  final VoiceRepository voice;
  final PartyRepository parties;
  final TextReader reader;

  /// Reads [photoPath] (already kept in app storage) into a review draft.
  Future<InvoiceReviewDraft> analyze(String photoPath, ProductSearchIndex index) async {
    final page = await reader.read(photoPath);
    if (page.isEmpty) {
      throw const VisionException('No text found. Take the photo again: flat, in good light, the whole bill in view.');
    }
    final words = [for (final w in page.words) w.toJson()];
    final parsed = await Isolate.run(() => parseInvoice(OcrPage([for (final j in words) OcrWord.fromJson(j)])),
        debugName: 'invoice-parser');
    AppLog.info('Invoice photo: ${page.words.length} words, ${parsed.lines.length} rows, '
        'header ${parsed.headerFound}, total ${parsed.totalPaise}');
    final matches = await matchNamesInBackground(
      index.entries,
      await voice.aliases(),
      [for (final l in parsed.lines) invoiceNameTokens(l.itemText)],
    );

    final ids = {
      for (final m in matches)
        if (m.best != null && m.best!.score >= kSuggestScore) m.best!.productId,
    };
    final packs = await products.packUnitsFor(ids);
    final gst = {for (final p in await products.byIds(ids.toList())) p.product.id: p.product.gstBp};

    final rows = <ReviewRow>[];
    for (var i = 0; i < parsed.lines.length; i++) {
      final l = parsed.lines[i];
      final m = matches[i];
      final row = ReviewRow(
        itemText: l.itemText,
        packHint: l.packHint,
        suggestions: [
          for (final c in m.candidates) RowSuggestion(c.productId, _name(c.entry), c.score),
        ],
        matchConfident: m.isConfident,
        batch: l.batch,
        expiry: l.expiry,
        expiryText: l.expiryText,
        qty: l.qty ?? 0,
        free: l.free,
        ratePaise: l.ratePaise ?? 0,
        mrpPaise: l.mrpPaise ?? 0,
        amountPaise: l.amountPaise ?? 0,
        top: l.top,
        bottom: l.bottom,
      );
      final best = m.best;
      if (best != null && best.score >= kSuggestScore) {
        final pack = packs[best.productId]!;
        row.choose(best.productId, _name(best.entry), pack.defaultSale,
            perStrip: pack.levels.length > 1 ? pack.defaultSale.unitsPer : null,
            gstBp: gst[best.productId],
            byUser: false);
      }
      rows.add(row);
    }

    int? supplierId;
    if (parsed.supplierText.isNotEmpty) {
      final key = normalizeText(parsed.supplierText);
      for (final s in await parties.suppliers()) {
        final n = normalizeText(s.name);
        if (n.length >= 4 && (key.contains(n) || n.contains(key))) {
          supplierId = s.id;
          break;
        }
      }
    }

    final draft = InvoiceReviewDraft(
      uuid: const Uuid().v4(),
      photoPath: photoPath,
      supplierId: supplierId,
      supplierText: parsed.supplierText,
      invoiceNo: parsed.invoiceNo,
      invoiceDate: parsed.invoiceDate,
      totalPaise: parsed.totalPaise,
      rows: rows,
    );
    await saveDraft(draft);
    return draft;
  }

  static String _name(ProductSearchEntry e) => [e.name, e.strength].where((s) => s.isNotEmpty).join(' ');

  // ---------------------------------------------------------- draft

  Future<void> saveDraft(InvoiceReviewDraft? d) async {
    try {
      await db.putSetting(kSettingInvoiceDraft, d == null ? '' : jsonEncode(d.toJson()));
    } catch (e, st) {
      AppLog.error('Could not save invoice draft', e, st);
    }
  }

  /// The review the user had not saved (app was closed or killed), unless
  /// it was saved after all.
  Future<InvoiceReviewDraft?> loadDraft() async {
    final raw = await db.getSetting(kSettingInvoiceDraft);
    if (raw == null || raw.isEmpty) return null;
    try {
      final d = InvoiceReviewDraft.fromJson(jsonDecode(raw) as Map<String, Object?>);
      final done = await (db.select(db.purchases)..where((p) => p.uuid.equals(d.uuid))).getSingleOrNull();
      if (done != null) {
        await saveDraft(null);
        return null;
      }
      return d;
    } catch (e) {
      AppLog.warn('Discarding unreadable invoice draft: $e');
      await saveDraft(null);
      return null;
    }
  }

  // ---------------------------------------------------------- save

  /// Errors that block saving, by row index.
  static Map<int, List<RowIssue>> issues(InvoiceReviewDraft d, DateTime today) => {
        for (var i = 0; i < d.rows.length; i++)
          if (validateInvoiceRow(d.rows[i], today) case final list when list.isNotEmpty) i: list,
      };

  /// One purchase, all rows, one transaction (InventoryService). Learns the
  /// printed names the user had to correct, so the next invoice matches.
  Future<PurchaseResult> save(InvoiceReviewDraft d, {DateTime? today}) async {
    if (d.rows.isEmpty) throw const StockException('There are no items to save');
    final now = today ?? DateTime.now();
    for (var i = 0; i < d.rows.length; i++) {
      final e = validateInvoiceRow(d.rows[i], now).where((x) => x.isError).firstOrNull;
      if (e != null) throw StockException('Row ${i + 1}: ${e.message}');
    }
    final matched = d.rows.where((r) => r.matchConfident && !r.userPicked).length;
    final r = await inventory.recordPurchase(
      PurchaseDraft(
        uuid: d.uuid,
        supplierId: d.supplierId,
        invoiceNo: d.invoiceNo.trim(),
        invoiceDate: d.invoiceDate,
        totalPaise: d.totalPaise ?? d.sumPaise,
        photoPath: d.photoPath,
        source: StockSource.image,
        lines: [for (final row in d.rows) row.toDraft()],
      ),
      evidence: Evidence(
        path: d.photoPath,
        transcript: [for (final row in d.rows) row.itemText].join(' | '),
        confidence: d.rows.isEmpty ? null : matched / d.rows.length,
      ),
    );
    for (final row in d.rows) {
      final best = row.suggestions.firstOrNull;
      final corrected = row.userPicked && (best == null || best.productId != row.productId || !row.matchConfident);
      final phrase = invoiceNameTokens(row.itemText).join(' ');
      if (corrected && phrase.isNotEmpty && row.productId != null) {
        try {
          await voice.learnAlias(phrase, row.productId!, source: 'image');
        } catch (e) {
          AppLog.warn('Could not learn invoice name "$phrase": $e');
        }
      }
    }
    await saveDraft(null);
    return r;
  }
}

/// Best guess for a row, for tests and the review screen.
VoiceCandidate? bestCandidate(VoiceMatchResult m) => m.best != null && m.best!.score >= kSuggestScore ? m.best : null;
