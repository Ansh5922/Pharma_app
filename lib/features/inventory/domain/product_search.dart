import 'dart:math' as math;

import '../../../core/search/fuzzy.dart';
import '../../../core/text_normalizer.dart';

/// One searchable product. Built once from the products table and kept in
/// memory (5,000 products is ~1 MB), refreshed when products are edited.
class ProductSearchEntry {
  ProductSearchEntry({
    required this.id,
    required this.name,
    required this.strength,
    required this.form,
    required String composition,
    this.barcode,
    this.saleCount = 0,
  })  : norm = productSearchKey(name, strength),
        compositionNorm = normalizeText(composition) {
    tokens = norm.split(' ').where((t) => t.isNotEmpty).toList(growable: false);
    tokenIsNumber = [for (final t in tokens) isNumeric(t)];
    tokenSound = [for (final t in tokens) soundClass(t)];
    compact = tokens.join();
    compositionTokens =
        compositionNorm.split(' ').where((t) => t.length > 1).toList(growable: false);
  }

  final int id;
  final String name;
  final String strength;
  final String form;
  final String norm;
  final String compositionNorm;
  final String? barcode;
  final int saleCount;
  late final List<String> tokens;
  late final List<bool> tokenIsNumber;
  late final List<String> tokenSound;
  late final String compact;
  late final List<String> compositionTokens;
}

enum MatchKind { barcode, exact, prefix, tokens, composition, fuzzy }

class SearchHit {
  const SearchHit(this.entry, this.score, this.kind);
  final ProductSearchEntry entry;
  final double score;
  final MatchKind kind;
  int get id => entry.id;

  @override
  String toString() => 'SearchHit(${entry.norm}, ${score.toStringAsFixed(3)}, ${kind.name})';
}

/// Typed search: prefix + any-order token prefix + composition + fuzzy.
/// Pure and synchronous so it can run inline (debounced) or in an isolate.
class ProductSearchIndex {
  ProductSearchIndex(List<ProductSearchEntry> entries)
      : entries = List.unmodifiable(entries),
        _byId = {for (final e in entries) e.id: e};

  static final empty = ProductSearchIndex(const []);

  final List<ProductSearchEntry> entries;
  final Map<int, ProductSearchEntry> _byId;

  ProductSearchEntry? byId(int id) => _byId[id];
  int get length => entries.length;

  List<SearchHit> search(String query, {int limit = 30}) {
    final raw = query.trim();
    final q = normalizeText(raw);
    if (q.isEmpty) return const [];
    final qTokens = q.split(' ');
    final qCompact = qTokens.join();
    final qIsNumber = [for (final t in qTokens) isNumeric(t)];
    final qSound = [for (final t in qTokens) soundClass(t)];
    final hits = <SearchHit>[];

    for (final e in entries) {
      double score;
      MatchKind kind;
      if (e.barcode != null && e.barcode == raw) {
        score = 1.3;
        kind = MatchKind.barcode;
      } else if (e.norm == q) {
        score = 1.2;
        kind = MatchKind.exact;
      } else if (e.compact.startsWith(qCompact)) {
        // Shorter names first: "pan" ranks "Pan 40" above "Pantocid 40".
        score = 1.0 + 0.1 * qCompact.length / e.compact.length;
        kind = MatchKind.prefix;
      } else if (_allTokensPrefix(qTokens, e.tokens)) {
        score = 0.92;
        kind = MatchKind.tokens;
      } else {
        score = 0;
        kind = MatchKind.fuzzy;
        final f = _fuzzy(qTokens, qIsNumber, qSound, e);
        if (f > 0) score = 0.5 + 0.35 * f;
        if (score < 0.7 && qCompact.length >= 3 && _allTokensPrefix(qTokens, e.compositionTokens)) {
          score = 0.7;
          kind = MatchKind.composition;
        }
      }
      if (score <= 0) continue;
      score += _popularity(e.saleCount);
      hits.add(SearchHit(e, score, kind));
    }
    hits.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.entry.norm.compareTo(b.entry.norm);
    });
    return hits.length > limit ? hits.sublist(0, limit) : hits;
  }

  static double _popularity(int saleCount) =>
      saleCount <= 0 ? 0 : math.min(0.04, math.log(1 + saleCount) / 150);

  /// Every query token is a prefix of a distinct entry token (any order).
  static bool _allTokensPrefix(List<String> q, List<String> tokens) {
    if (tokens.isEmpty) return false;
    final used = List<bool>.filled(tokens.length, false);
    for (final t in q) {
      var ok = false;
      for (var i = 0; i < tokens.length; i++) {
        if (!used[i] && tokens[i].startsWith(t)) {
          used[i] = true;
          ok = true;
          break;
        }
      }
      if (!ok) return false;
    }
    return true;
  }

  /// Average best similarity of query tokens; 0 when any token has no match.
  /// Numbers must match exactly (by prefix): "500" never matches "650".
  static double _fuzzy(List<String> q, List<bool> qIsNumber, List<String> qSound, ProductSearchEntry entry) {
    final tokens = entry.tokens;
    var total = 0.0;
    for (var qi = 0; qi < q.length; qi++) {
      final t = q[qi];
      var best = 0.0;
      for (var ei = 0; ei < tokens.length; ei++) {
        final e = tokens[ei];
        double s;
        if (e.startsWith(t)) {
          s = 1;
        } else if (qIsNumber[qi] || entry.tokenIsNumber[ei] || t.length < 4) {
          s = 0;
        } else if (entry.tokenSound[ei] != qSound[qi]) {
          s = 0;
        } else {
          s = jaroWinkler(t, e.length > t.length + 3 ? e.substring(0, t.length + 3) : e);
          if (s < 0.84) s = 0;
        }
        if (s > best) best = s;
        if (best == 1) break;
      }
      if (best == 0) return 0;
      total += best;
    }
    return total / q.length;
  }
}

/// Small fuzzy index for names (customers, suppliers).
class NameIndex<T> {
  NameIndex(Iterable<T> items, String Function(T) name)
      : _items = [for (final i in items) (i, normalizeText(name(i)))];

  final List<(T, String)> _items;

  List<T> search(String query, {int limit = 10}) {
    final q = normalizeText(query);
    if (q.isEmpty) return const [];
    final scored = <(T, double)>[];
    for (final (item, n) in _items) {
      double s = 0;
      if (n.startsWith(q)) {
        s = 1;
      } else if (n.split(' ').any((t) => t.startsWith(q))) {
        s = 0.9;
      } else if (q.length >= 3) {
        final jw = jaroWinkler(q, n.length > q.length + 2 ? n.substring(0, q.length + 2) : n);
        if (jw >= 0.85) s = jw * 0.8;
      }
      if (s > 0) scored.add((item, s));
    }
    scored.sort((a, b) => b.$2.compareTo(a.$2));
    return [for (final s in scored.take(limit)) s.$1];
  }
}
