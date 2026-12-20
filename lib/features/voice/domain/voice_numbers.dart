/// Spoken quantities in Hindi, English and digits, including halves
/// (aadha, dedh, dhai, saadhe teen, "one and a half").
library;

import 'transliteration.dart';

/// An exact quantity as a fraction (halves are common: "dedh patta").
class SpokenQty {
  const SpokenQty(this.num, [this.den = 1]) : assert(den > 0);
  final int num;
  final int den;

  bool get isWhole => num % den == 0;
  int get whole => num ~/ den;

  /// Base units for a pack of [unitsPer], or null if not a whole number
  /// (1.5 strips of 15 = 22.5 tablets cannot be sold).
  int? toBase(int unitsPer) {
    final n = num * unitsPer;
    return n % den == 0 ? n ~/ den : null;
  }

  @override
  String toString() {
    if (isWhole) return '$whole';
    final w = num ~/ den;
    final rest = num % den;
    if (den == 2 && rest == 1) return w == 0 ? '½' : '$w½';
    return '$num/$den';
  }

  @override
  bool operator ==(Object other) => other is SpokenQty && other.num * den == num * other.den;
  @override
  int get hashCode => (num / den).hashCode;
}

/// Hindi 1..100 in Devanagari; Latin forms are derived through the same
/// transliteration the recogniser output goes through, plus common spellings.
const _hindiDeva = [
  'एक', 'दो', 'तीन', 'चार', 'पाँच', 'छह', 'सात', 'आठ', 'नौ', 'दस',
  'ग्यारह', 'बारह', 'तेरह', 'चौदह', 'पंद्रह', 'सोलह', 'सत्रह', 'अठारह', 'उन्नीस', 'बीस',
  'इक्कीस', 'बाईस', 'तेईस', 'चौबीस', 'पच्चीस', 'छब्बीस', 'सत्ताईस', 'अट्ठाईस', 'उनतीस', 'तीस',
  'इकतीस', 'बत्तीस', 'तैंतीस', 'चौंतीस', 'पैंतीस', 'छत्तीस', 'सैंतीस', 'अड़तीस', 'उनतालीस', 'चालीस',
  'इकतालीस', 'बयालीस', 'तैंतालीस', 'चवालीस', 'पैंतालीस', 'छियालीस', 'सैंतालीस', 'अड़तालीस', 'उनचास', 'पचास',
  'इक्यावन', 'बावन', 'तिरपन', 'चौवन', 'पचपन', 'छप्पन', 'सत्तावन', 'अट्ठावन', 'उनसठ', 'साठ',
  'इकसठ', 'बासठ', 'तिरसठ', 'चौंसठ', 'पैंसठ', 'छियासठ', 'सड़सठ', 'अड़सठ', 'उनहत्तर', 'सत्तर',
  'इकहत्तर', 'बहत्तर', 'तिहत्तर', 'चौहत्तर', 'पचहत्तर', 'छिहत्तर', 'सतहत्तर', 'अठहत्तर', 'उनासी', 'अस्सी',
  'इक्यासी', 'बयासी', 'तिरासी', 'चौरासी', 'पचासी', 'छियासी', 'सत्तासी', 'अट्ठासी', 'नवासी', 'नब्बे',
  'इक्यानवे', 'बानवे', 'तिरानवे', 'चौरानवे', 'पचानवे', 'छियानवे', 'सत्तानवे', 'अट्ठानवे', 'निन्यानवे', 'सौ',
];

/// Extra Latin spellings people (and English-locale recognisers) write.
const _hindiLatinExtra = <String, int>{
  'ek': 1, 'do': 2, 'teen': 3, 'tin': 3, 'char': 4, 'chaar': 4, 'panch': 5, 'paanch': 5, 'paach': 5,
  'chhe': 6, 'che': 6, 'chhah': 6, 'chah': 6, 'chheh': 6, 'cheh': 6, 'chha': 6, 'saat': 7, 'sat': 7,
  'aath': 8, 'ath': 8, 'nau': 9, 'das': 10, 'dus': 10,
  'gyarah': 11, 'gyara': 11, 'barah': 12, 'bara': 12, 'terah': 13, 'tera': 13, 'chaudah': 14, 'chauda': 14,
  'pandrah': 15, 'pandra': 15, 'solah': 16, 'sola': 16, 'satrah': 17, 'satra': 17, 'atharah': 18, 'athara': 18,
  'unnis': 19, 'unees': 19, 'bees': 20, 'bis': 20, 'pachchis': 25, 'pachis': 25, 'pachees': 25,
  'tees': 30, 'chalis': 40, 'chaalis': 40, 'chalees': 40, 'pachas': 50, 'pachaas': 50, 'saath': 60,
  'sattar': 70, 'assi': 80, 'nabbe': 90, 'sau': 100,
};

const _englishUnits = <String, int>{
  'one': 1, 'two': 2, 'three': 3, 'four': 4, 'five': 5, 'six': 6, 'seven': 7, 'eight': 8, 'nine': 9,
};
const _englishTeens = <String, int>{
  'ten': 10, 'eleven': 11, 'twelve': 12, 'thirteen': 13, 'fourteen': 14, 'fifteen': 15,
  'sixteen': 16, 'seventeen': 17, 'eighteen': 18, 'nineteen': 19,
};
const _englishTens = <String, int>{
  'twenty': 20, 'thirty': 30, 'forty': 40, 'fourty': 40, 'fifty': 50, 'sixty': 60,
  'seventy': 70, 'eighty': 80, 'ninety': 90,
};

/// Fractions on their own or before "sau" (dedh sau = 150).
const _fractions = <String, SpokenQty>{
  'aadha': SpokenQty(1, 2), 'adha': SpokenQty(1, 2), 'aadhi': SpokenQty(1, 2), 'adhi': SpokenQty(1, 2),
  'half': SpokenQty(1, 2),
  'dedh': SpokenQty(3, 2), 'derh': SpokenQty(3, 2), 'dhed': SpokenQty(3, 2), 'dhedh': SpokenQty(3, 2),
  'dhai': SpokenQty(5, 2), 'dhaai': SpokenQty(5, 2), 'dhayi': SpokenQty(5, 2), 'arhai': SpokenQty(5, 2),
  'adhai': SpokenQty(5, 2),
};
const _saadhe = {'saadhe', 'sadhe', 'sade', 'saade', 'sarhe'};

/// Exact spellings first; folded spellings only where unambiguous
/// ("saat" = 7 and "saath" = 60 both fold to "sat", so "sat" is exact-only).
final Map<String, int> _hindiExact = () {
  final m = <String, int>{};
  for (var i = 0; i < _hindiDeva.length; i++) {
    m[devanagariToLatin(_hindiDeva[i])] = i + 1;
  }
  for (final e in _hindiLatinExtra.entries) {
    m.putIfAbsent(e.key, () => e.value);
  }
  return m;
}();

final Map<String, int> _hindiByFold = () {
  final m = <String, int>{};
  final clash = <String>{};
  for (final e in _hindiExact.entries) {
    final k = foldSpelling(e.key);
    if (m.containsKey(k) && m[k] != e.value) clash.add(k);
    m[k] = e.value;
  }
  for (final k in clash) {
    m.remove(k);
  }
  return m;
}();

final Map<String, SpokenQty> _fractionsByFold = {
  for (final e in _fractions.entries) foldSpelling(e.key): e.value,
  for (final e in {'आधा': const SpokenQty(1, 2), 'डेढ़': const SpokenQty(3, 2), 'ढाई': const SpokenQty(5, 2)}.entries)
    foldSpelling(devanagariToLatin(e.key)): e.value,
};
final Set<String> _saadheFold = {
  for (final s in _saadhe) foldSpelling(s),
  foldSpelling(devanagariToLatin('साढ़े')),
};

/// Devanagari number words, for the Hindi model's vocabulary.
List<String> get hindiNumberWordsDevanagari =>
    [..._hindiDeva, 'आधा', 'डेढ़', 'ढाई', 'साढ़े'];

/// English number words, for the English model's vocabulary.
List<String> get englishNumberWords =>
    [..._englishUnits.keys, ..._englishTeens.keys, ..._englishTens.keys, 'hundred', 'half', 'and', 'a'];

/// Latin Hindi number words (common spellings), for an English model's vocabulary.
List<String> get hindiNumberWordsLatin => [..._hindiLatinExtra.keys, ..._fractions.keys, ..._saadhe];

bool _isDigits(String t) => RegExp(r'^\d+(\.\d+)?$').hasMatch(t);

SpokenQty? _digits(String t) {
  if (!_isDigits(t)) return null;
  final dot = t.indexOf('.');
  if (dot < 0) return SpokenQty(int.parse(t));
  final frac = t.substring(dot + 1);
  if (frac == '5') return SpokenQty(int.parse(t.substring(0, dot)) * 2 + 1, 2);
  if (RegExp(r'^0+$').hasMatch(frac)) return SpokenQty(int.parse(t.substring(0, dot)));
  return null; // 2.25 strips is not a thing anyone sells
}

int? _hindi(String t) => _hindiExact[t] ?? _hindiByFold[foldSpelling(t)];

/// A number found in a token list: tokens [start, end) mean [value].
class NumberSpan {
  const NumberSpan(this.start, this.end, this.value);
  final int start;
  final int end;
  final SpokenQty value;
  @override
  String toString() => 'NumberSpan($start-$end: $value)';
}

/// Finds numbers in [tokens] (already lower-case, normalised), greedily
/// joining multi-word numbers: "do sau", "ek sau bees", "dedh sau",
/// "saadhe teen", "twenty five", "one hundred and twenty", "one and a half",
/// and strength-style "six fifty" (= 650).
List<NumberSpan> findNumbers(List<String> tokens) {
  final spans = <NumberSpan>[];
  var i = 0;
  while (i < tokens.length) {
    final span = _numberAt(tokens, i);
    if (span == null) {
      i++;
      continue;
    }
    spans.add(span);
    i = span.end;
  }
  return spans;
}

String? _t(List<String> tokens, int i) => i < tokens.length ? tokens[i] : null;

NumberSpan? _numberAt(List<String> tokens, int i) {
  final t = tokens[i];

  // Digits: "650", "2.5"
  final d = _digits(t);
  if (d != null) return NumberSpan(i, i + 1, d);

  // saadhe N -> N + 1/2
  if (_saadheFold.contains(foldSpelling(t))) {
    final next = _t(tokens, i + 1);
    final n = next == null ? null : (_hindi(next) ?? _englishUnits[next] ?? _digits(next)?.whole);
    if (n != null) return NumberSpan(i, i + 2, SpokenQty(n * 2 + 1, 2));
    return null;
  }

  // Fractions, possibly "dedh sau"
  final f = _fractionsByFold[foldSpelling(t)];
  if (f != null) {
    if (_isHundred(_t(tokens, i + 1))) {
      return NumberSpan(i, i + 2, SpokenQty(f.num * 100, f.den).isWhole ? SpokenQty(f.num * 100 ~/ f.den) : f);
    }
    return NumberSpan(i, i + 1, f);
  }

  // English
  if (_englishUnits.containsKey(t) || _englishTeens.containsKey(t) || _englishTens.containsKey(t) ||
      (t == 'a' && _isHundred(_t(tokens, i + 1)))) {
    return _english(tokens, i);
  }

  // Hindi: N [sau [M]]
  final h = _hindi(t);
  if (h != null) {
    if (h < 100 && _isHundred(_t(tokens, i + 1))) {
      final rest = _t(tokens, i + 2);
      final m = rest == null ? null : _hindi(rest);
      if (m != null && m < 100) return NumberSpan(i, i + 3, SpokenQty(h * 100 + m));
      return NumberSpan(i, i + 2, SpokenQty(h * 100));
    }
    if (h == 100) {
      final rest = _t(tokens, i + 1);
      final m = rest == null ? null : _hindi(rest);
      if (m != null && m < 100) return NumberSpan(i, i + 2, SpokenQty(100 + m));
    }
    return NumberSpan(i, i + 1, SpokenQty(h));
  }
  return null;
}

bool _isHundred(String? t) => t != null && (t == 'hundred' || foldSpelling(t) == 'sau');

NumberSpan _english(List<String> tokens, int start) {
  var i = start;
  var total = 0;
  var current = 0;
  bool consumedAny = false;

  int? small(int at) {
    final t = _t(tokens, at);
    if (t == null) return null;
    return _englishUnits[t] ?? _englishTeens[t] ?? _englishTens[t];
  }

  // "a hundred"
  if (tokens[i] == 'a') {
    current = 1;
    i++;
  }
  while (i < tokens.length) {
    final t = tokens[i];
    if (_isHundred(t)) {
      current = (current == 0 ? 1 : current) * 100;
      total += current;
      current = 0;
      i++;
      consumedAny = true;
      // "one hundred and twenty"
      if (_t(tokens, i) == 'and' && small(i + 1) != null) i++;
      continue;
    }
    final v = small(i);
    if (v == null) break;
    if (current == 0) {
      current = v;
    } else if (current >= 20 && current % 10 == 0 && v < 10) {
      current += v; // twenty five
    } else if (current < 10 && total == 0 && (v >= 10 && v % 10 == 0 || (v >= 10 && v < 20))) {
      // "six fifty" (650), "one twenty" (120): how strengths are said
      current = current * 100 + v;
      final next = small(i + 1);
      if (v >= 20 && next != null && next < 10) {
        current += next;
        i++;
      }
      i++;
      break;
    } else {
      break;
    }
    i++;
    consumedAny = true;
  }
  total += current;
  // "one and a half", "two and half"
  if (_t(tokens, i) == 'and') {
    var j = i + 1;
    if (_t(tokens, j) == 'a') j++;
    if (_t(tokens, j) == 'half') return NumberSpan(start, j + 1, SpokenQty(total * 2 + 1, 2));
  }
  if (!consumedAny && total == 0) return NumberSpan(start, start + 1, SpokenQty(_englishUnits[tokens[start]] ?? 0));
  return NumberSpan(start, i, SpokenQty(total));
}
