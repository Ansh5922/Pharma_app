/// Matches spoken medicine names against THIS shop's products:
/// learned aliases first, then token match + Jaro-Winkler + a phonetic key,
/// boosted by sales frequency. Returns the top 3 with a confidence score.
library;

import 'dart:math' as math;

import '../../../core/search/fuzzy.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/domain/product_search.dart';
import 'transliteration.dart';

/// Auto-apply only when the best match is at least this good...
const kAutoConfidence = 0.85;

/// ...and this far ahead of the second best.
const kAutoGap = 0.10;

class VoiceCandidate {
  const VoiceCandidate(this.entry, this.score, {this.viaAlias = false});
  final ProductSearchEntry entry;
  final double score;
  final bool viaAlias;
  int get productId => entry.id;

  @override
  String toString() => 'VoiceCandidate(${entry.norm}, ${score.toStringAsFixed(3)}${viaAlias ? ', alias' : ''})';
}

class VoiceMatchResult {
  const VoiceMatchResult(this.candidates);
  static const none = VoiceMatchResult([]);

  /// Best first, at most 3.
  final List<VoiceCandidate> candidates;

  VoiceCandidate? get best => candidates.firstOrNull;
  double get confidence => best?.score ?? 0;
  double get gap => candidates.length < 2 ? confidence : confidence - candidates[1].score;

  /// Safe to act without asking: confident and clearly ahead of the rest.
  bool get isConfident => best != null && confidence >= kAutoConfidence && gap >= kAutoGap;
}

/// Sound-alike key: "crocin" / "krosin" -> "krsn", "combiflam" / "kombiphlem" -> "kmbflm".
String phoneticKey(String word) {
  var s = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  if (s.isEmpty) return '';
  s = s.replaceAll('ph', 'f').replaceAll('ck', 'k');
  s = s.replaceAllMapped(RegExp(r'c(?=[eiy])'), (_) => 's').replaceAll('c', 'k');
  s = s.replaceAll('q', 'k').replaceAll('x', 'ks').replaceAll('z', 'j').replaceAll('w', 'v');
  s = s.replaceAllMapped(RegExp(r'([kgtdbjps])h'), (m) => m[1]!); // aspirates; "sh" -> "s"
  final first = s[0];
  final rest = s.substring(1).replaceAll(RegExp(r'[aeiouyh]'), '');
  final key = ('aeiouy'.contains(first) ? 'a' : first) + rest;
  return key.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);
}

class _Prepared {
  _Prepared(this.entry)
      : words = [for (final t in entry.tokens) if (!isNumeric(t)) t],
        numbers = [for (final t in entry.tokens) if (isNumeric(t)) t] {
    folded = [for (final w in words) foldSpelling(w)];
    keys = [for (final w in words) phoneticKey(w)];
    compact = foldSpelling(words.join());
    compactKey = phoneticKey(words.join());
  }
  final ProductSearchEntry entry;
  final List<String> words;
  final List<String> numbers;
  late final List<String> folded;
  late final List<String> keys;
  late final String compact;
  late final String compactKey;
}

class _Query {
  _Query(List<String> tokens)
      : words = [for (final t in tokens) if (!isNumeric(t)) t],
        numbers = [for (final t in tokens) if (isNumeric(t)) t] {
    folded = [for (final w in words) foldSpelling(w)];
    keys = [for (final w in words) phoneticKey(w)];
    compact = foldSpelling(words.join());
    compactKey = phoneticKey(words.join());
  }
  final List<String> words;
  final List<String> numbers;
  late final List<String> folded;
  late final List<String> keys;
  late final String compact;
  late final String compactKey;
}

class VoiceProductMatcher {
  VoiceProductMatcher(List<ProductSearchEntry> entries, {Map<String, int> aliases = const {}})
      : _products = [for (final e in entries) if (e.tokens.isNotEmpty) _Prepared(e)],
        _aliases = {for (final a in aliases.entries) normalizeText(a.key): a.value};

  final List<_Prepared> _products;
  final Map<String, int> _aliases;

  /// [tokens]: the spoken name in Latin, lower case ("dolo", "650").
  VoiceMatchResult match(List<String> tokens) {
    final q = [for (final t in tokens) if (t.isNotEmpty) t];
    if (q.isEmpty || _products.isEmpty) return VoiceMatchResult.none;
    final phrase = q.join(' ');

    final query = _Query(q);
    if (query.words.isEmpty) return VoiceMatchResult.none;

    final scored = <VoiceCandidate>[];
    final aliasId = _aliases[phrase];
    for (final p in _products) {
      if (p.entry.id == aliasId) {
        scored.add(VoiceCandidate(p.entry, 0.98, viaAlias: true));
        continue;
      }
      final s = _score(query, p);
      if (s > 0.3) scored.add(VoiceCandidate(p.entry, math.min(s, aliasId == null ? 1.0 : 0.9)));
    }
    scored.sort((a, b) {
      final c = b.score.compareTo(a.score);
      return c != 0 ? c : a.entry.norm.length.compareTo(b.entry.norm.length);
    });
    return VoiceMatchResult(scored.take(3).toList(growable: false));
  }

  static double _score(_Query q, _Prepared p) {
    // Word by word: each spoken word to its best product word (used once).
    final usedWord = List<bool>.filled(p.words.length, false);
    var wordTotal = 0.0;
    var matchedWords = 0;
    for (var qi = 0; qi < q.words.length; qi++) {
      var best = 0.0;
      var bestIdx = -1;
      for (var i = 0; i < p.words.length; i++) {
        if (usedWord[i]) continue;
        final s = _wordSim(q.words[qi], q.folded[qi], q.keys[qi], p.words[i], p.folded[i], p.keys[i]);
        if (s > best) {
          best = s;
          bestIdx = i;
          if (s == 1) break;
        }
      }
      if (bestIdx >= 0 && best >= 0.6) {
        usedWord[bestIdx] = true;
        matchedWords++;
      }
      wordTotal += best;
    }
    var wordScore = wordTotal / q.words.length;

    // Split or joined words: "combi flam" vs "combiflam", "pand" vs "pan d".
    if (wordScore < 0.97) {
      final joined = q.compact == p.compact
          ? 0.97
          : math.max(_jw(q.compact, p.compact, 0.9), q.compactKey == p.compactKey && p.compactKey.length >= 3 ? 0.9 : 0.0);
      if (joined > wordScore) {
        wordScore = joined;
        matchedWords = p.words.length;
      }
    }
    if (wordScore < 0.55) return 0;

    // Numbers are the strength: must match exactly; unspoken is fine.
    var numberScore = 1.0;
    var matchedNumbers = 0;
    for (final n in q.numbers) {
      if (p.numbers.contains(n)) {
        matchedNumbers++;
      } else {
        numberScore = 0.55; // said "500", product is 650: probably another product
      }
    }

    // How much of the product name was said ("Crocin" vs "Crocin Advance 500").
    final productParts = p.words.length + p.numbers.length;
    final said = math.min(matchedWords, p.words.length) + matchedNumbers;
    final coverage = productParts == 0 ? 1.0 : said / productParts;

    final popularity = p.entry.saleCount <= 0 ? 0.0 : math.min(0.03, math.log(1 + p.entry.saleCount) / 200);
    return (0.72 * wordScore + 0.28 * coverage) * numberScore + popularity;
  }

  static double _wordSim(String w, String fw, String kw, String t, String ft, String kt) {
    if (w == t) return 1;
    if (fw == ft) return 0.97;
    if (kw.length >= 2 && kw == kt) return 0.9;
    if (w.length >= 3 && t.startsWith(w)) return 0.72 + 0.2 * w.length / t.length;
    if (t.length >= 3 && w.startsWith(t)) return 0.8;
    final jw = _jw(fw, ft, 0.82);
    final jk = kw.length >= 3 && kt.length >= 3 ? _jw(kw, kt, 0.88) * 0.92 : 0.0;
    return math.max(jw * 0.95, jk);
  }

  static double _jw(String a, String b, double min) {
    if (a.isEmpty || b.isEmpty) return 0;
    final s = jaroWinkler(a, b);
    return s >= min ? s : 0;
  }
}
