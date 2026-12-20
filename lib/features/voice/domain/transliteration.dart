/// Devanagari <-> simple Latin, tuned for matching spoken Hindi/Hinglish
/// against product names, not for linguistically correct romanisation.
///
/// Hindi recognisers (Vosk hi, Android hi-IN) write "दो गोली डोलो बेचा";
/// the parser and matcher work on "do goli dolo becha".
library;

const _vowels = <String, String>{
  'अ': 'a', 'आ': 'aa', 'इ': 'i', 'ई': 'ii', 'उ': 'u', 'ऊ': 'uu', 'ऋ': 'ri',
  'ए': 'e', 'ऐ': 'ai', 'ओ': 'o', 'औ': 'au', 'ऑ': 'o', 'ऍ': 'e', 'ऎ': 'e', 'ऒ': 'o',
};

const _matras = <String, String>{
  'ा': 'aa', 'ि': 'i', 'ी': 'ii', 'ु': 'u', 'ू': 'uu', 'ृ': 'ri',
  'े': 'e', 'ै': 'ai', 'ो': 'o', 'ौ': 'au', 'ॉ': 'o', 'ॅ': 'e', 'ॆ': 'e', 'ॊ': 'o',
};

const _consonants = <String, String>{
  'क': 'k', 'ख': 'kh', 'ग': 'g', 'घ': 'gh', 'ङ': 'n',
  'च': 'ch', 'छ': 'chh', 'ज': 'j', 'झ': 'jh', 'ञ': 'n',
  'ट': 't', 'ठ': 'th', 'ड': 'd', 'ढ': 'dh', 'ण': 'n',
  'त': 't', 'थ': 'th', 'द': 'd', 'ध': 'dh', 'न': 'n', 'ऩ': 'n',
  'प': 'p', 'फ': 'ph', 'ब': 'b', 'भ': 'bh', 'म': 'm',
  'य': 'y', 'र': 'r', 'ऱ': 'r', 'ल': 'l', 'ळ': 'l', 'व': 'v',
  'श': 'sh', 'ष': 'sh', 'स': 's', 'ह': 'h',
  // Precomposed nukta letters.
  'क़': 'q', 'ख़': 'kh', 'ग़': 'g', 'ज़': 'z', 'ड़': 'r', 'ढ़': 'rh', 'फ़': 'f', 'य़': 'y',
};

/// Consonant + nukta (U+093C) written as two code points.
const _nukta = <String, String>{
  'क': 'q', 'ख': 'kh', 'ग': 'g', 'ज': 'z', 'ड': 'r', 'ढ': 'rh', 'फ': 'f', 'य': 'y',
};

const _virama = '्';
const _nuktaSign = '़';
const _anusvara = 'ं';
const _chandrabindu = 'ँ';
const _visarga = 'ः';

bool hasDevanagari(String s) => RegExp(r'[\u0900-\u097F]').hasMatch(s);

/// Converts every Devanagari word in [text] to Latin; other text is kept.
String devanagariToLatin(String text) {
  if (!hasDevanagari(text)) return text;
  return text.replaceAllMapped(RegExp(r'[\u0900-\u097F]+'), (m) => _word(m[0]!));
}

class _Syl {
  _Syl(this.cons);
  String cons;
  String vowel = '';
  bool inherent = false;
  bool deleted = false;
  String tail = ''; // anusvara etc.
}

String _word(String w) {
  final runes = w.runes.map(String.fromCharCode).toList();
  final syl = <_Syl>[];
  final out = StringBuffer();
  void flush() {
    // Schwa deletion: word-final inherent "a" (if more than one syllable),
    // then V C a C V -> V C C V, right to left.
    if (syl.length > 1 && syl.last.inherent) syl.last.deleted = true;
    for (var i = syl.length - 2; i >= 1; i--) {
      final s = syl[i];
      if (!s.inherent || s.tail.isNotEmpty) continue;
      final prev = syl[i - 1];
      final next = syl[i + 1];
      final prevHasVowel = prev.vowel.isNotEmpty && !prev.deleted;
      final nextHasVowel = next.vowel.isNotEmpty && !next.deleted && next.cons.isNotEmpty;
      if (prevHasVowel && nextHasVowel) s.deleted = true;
    }
    for (final s in syl) {
      out.write(s.cons);
      if (!s.deleted) out.write(s.vowel);
      out.write(s.tail);
    }
    syl.clear();
  }

  for (var i = 0; i < runes.length; i++) {
    final ch = runes[i];
    final digit = ch.codeUnitAt(0) - 0x0966;
    if (digit >= 0 && digit <= 9) {
      flush();
      out.write(digit);
      continue;
    }
    if (_consonants.containsKey(ch)) {
      var c = _consonants[ch]!;
      if (i + 1 < runes.length && runes[i + 1] == _nuktaSign) {
        c = _nukta[ch] ?? c;
        i++;
      }
      final pending = syl.isNotEmpty && syl.last.vowel.isEmpty && !syl.last.inherent ? syl.last : null;
      if (pending != null) {
        pending.cons += c; // after a virama: consonant cluster
      } else {
        syl.add(_Syl(c));
      }
      final s = syl.last;
      s.vowel = 'a';
      s.inherent = true;
      continue;
    }
    if (ch == _virama) {
      if (syl.isNotEmpty) {
        syl.last
          ..vowel = ''
          ..inherent = false;
      }
      continue;
    }
    if (_matras.containsKey(ch)) {
      if (syl.isNotEmpty) {
        syl.last
          ..vowel = _matras[ch]!
          ..inherent = false;
      }
      continue;
    }
    if (_vowels.containsKey(ch)) {
      syl.add(_Syl('')
        ..vowel = _vowels[ch]!
        ..inherent = false);
      continue;
    }
    if (ch == _anusvara || ch == _chandrabindu) {
      if (syl.isNotEmpty) {
        syl.last
          ..inherent = false
          ..tail += 'n';
      } else {
        out.write('n');
      }
      continue;
    }
    if (ch == _visarga) {
      if (syl.isNotEmpty) syl.last.tail += 'h';
      continue;
    }
    // Danda, avagraha, other signs: word boundary.
    flush();
    if (ch == '।' || ch == '॥') out.write(' ');
  }
  flush();
  return out.toString();
}

/// Spelling-insensitive key for comparing romanised words: "aaya" = "aya",
/// "patta" = "pata", "teen" = "tin", "chhah" = "chah", "phata" = "fata".
String foldSpelling(String word) {
  var s = word.toLowerCase();
  s = s.replaceAll('ph', 'f').replaceAll('ee', 'i').replaceAll('oo', 'u');
  s = s.replaceAll('w', 'v').replaceAll('z', 'j').replaceAll('q', 'k');
  // Aspirates and "chh" fold onto the plain consonant; keep "ch" and "sh".
  s = s.replaceAll('chh', 'ch');
  s = s.replaceAllMapped(RegExp(r'([kgtdbjr])h'), (m) => m[1]!);
  // Doubled letters ("patta", "aaya", "dabba") collapse.
  s = s.replaceAllMapped(RegExp(r'(.)\1+'), (m) => m[1]!);
  return s;
}

const _latinToDevaConsonants = <String, String>{
  'chh': 'छ', 'kh': 'ख', 'gh': 'घ', 'ch': 'च', 'jh': 'झ', 'th': 'थ', 'dh': 'ध',
  'ph': 'फ', 'bh': 'भ', 'sh': 'श',
  'k': 'क', 'g': 'ग', 'j': 'ज', 't': 'ट', 'd': 'ड', 'n': 'न', 'p': 'प', 'b': 'ब', 'm': 'म',
  'y': 'य', 'r': 'र', 'l': 'ल', 'v': 'व', 'w': 'व', 's': 'स', 'h': 'ह', 'f': 'फ़', 'z': 'ज़', 'q': 'क',
};

const _latinVowelSign = <String, (String, String)>{
  // vowel: (independent, matra)
  'aa': ('आ', 'ा'), 'ai': ('ऐ', 'ै'), 'au': ('औ', 'ौ'), 'ee': ('ई', 'ी'), 'oo': ('ऊ', 'ू'),
  'a': ('अ', ''), 'i': ('इ', 'ि'), 'u': ('उ', 'ु'), 'e': ('ए', 'े'), 'o': ('ओ', 'ो'),
};

/// Best-effort Latin -> Devanagari, used only to put product names into the
/// vocabulary of a Hindi speech model ("dolo" -> "डोलो"). Words the model does
/// not know are ignored by Vosk, so a rough spelling costs nothing.
String latinToDevanagari(String word) {
  var s = word.toLowerCase().replaceAll(RegExp(r'[^a-z]'), '');
  // English spelling -> sound: "c" before e/i/y is "s", otherwise "k"; "x" = "ks".
  s = s.replaceAllMapped(RegExp(r'c(?=[eiy])'), (_) => 's').replaceAll('ck', 'k').replaceAll('c', 'k');
  s = s.replaceAll('x', 'ks').replaceAll(RegExp(r'y(?=[^aeiou]|$)'), 'i');
  final out = StringBuffer();
  var i = 0;
  var afterConsonant = false;
  while (i < s.length) {
    String? cons;
    for (final len in const [3, 2, 1]) {
      if (i + len <= s.length && _latinToDevaConsonants.containsKey(s.substring(i, i + len))) {
        cons = s.substring(i, i + len);
        break;
      }
    }
    if (cons != null) {
      if (afterConsonant) out.write(_virama);
      out.write(_latinToDevaConsonants[cons]);
      i += cons.length;
      afterConsonant = true;
      continue;
    }
    String? v;
    for (final len in const [2, 1]) {
      if (i + len <= s.length && _latinVowelSign.containsKey(s.substring(i, i + len))) {
        v = s.substring(i, i + len);
        break;
      }
    }
    if (v == null) {
      i++;
      continue;
    }
    final (indep, matra) = _latinVowelSign[v]!;
    out.write(afterConsonant ? matra : indep);
    afterConsonant = false;
    i += v.length;
  }
  return out.toString();
}
