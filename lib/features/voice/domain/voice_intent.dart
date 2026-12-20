/// Rule-based command parser (no LLM): Hindi, English and mixed speech in any
/// word order. Turns a transcript into an intent, a quantity + unit, and the
/// words that name the medicine (matched later by VoiceProductMatcher).
library;

import '../../../core/db/enums.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/domain/pack_units.dart';
import 'transliteration.dart';
import 'voice_numbers.dart';

enum VoiceIntent {
  // Stock changes (need a confirmation card or a confident match).
  addStock,
  sell,
  adjust,
  undoLast,
  // Read-only voice search (answer card + short spoken reply, no confirmation).
  stockOf,
  locate,
  substitutes,
  lowStockList,
  expiringList,
  priceOf,
  unknown;

  bool get isWrite => this == addStock || this == sell || this == adjust || this == undoLast;
  bool get needsProduct =>
      this == addStock || this == sell || this == adjust || this == stockOf || this == locate ||
      this == substitutes || this == priceOf;
}

class ParsedCommand {
  const ParsedCommand({
    required this.transcript,
    required this.normalized,
    required this.intent,
    this.qty,
    this.unit,
    this.productTokens = const [],
    this.adjustReason,
    this.adjustSign = -1,
    this.problem,
  });

  /// What the recogniser wrote (may be Devanagari).
  final String transcript;

  /// Latin, lower-case, normalised words the parser worked on.
  final String normalized;
  final VoiceIntent intent;
  final SpokenQty? qty;

  /// Canonical unit ("strip", "tablet", "box", "bottle"...) if one was said.
  final String? unit;

  /// Words naming the medicine, in spoken order. Numbers here may be the
  /// strength ("650") or, if no product has that strength, the quantity.
  final List<String> productTokens;
  final AdjustReason? adjustReason;
  final int adjustSign;

  /// Why the command cannot be used as is (shown to the user).
  final String? problem;

  String get productPhrase => productTokens.join(' ');

  ParsedCommand copyWith({VoiceIntent? intent, SpokenQty? qty, List<String>? productTokens}) => ParsedCommand(
        transcript: transcript,
        normalized: normalized,
        intent: intent ?? this.intent,
        qty: qty ?? this.qty,
        unit: unit,
        productTokens: productTokens ?? this.productTokens,
        adjustReason: adjustReason,
        adjustSign: adjustSign,
        problem: problem,
      );

  @override
  String toString() =>
      'ParsedCommand(${intent.name}, qty: $qty, unit: $unit, product: "$productPhrase"'
      '${adjustReason != null ? ', reason: ${adjustReason!.name}' : ''}${problem != null ? ', problem: $problem' : ''})';
}

// ---------------------------------------------------------------- lexicon
// Words are compared after foldSpelling(), so "aaya"/"aya"/"आया" all match.

const _sellWords = [
  'becha', 'beche', 'bechi', 'bech', 'bechna', 'bechdo', 'bika', 'biki', 'bike', 'bik',
  'sold', 'sell', 'sale', 'sales', 'diya', 'diye', 'di', 'dena', 'dijiye', 'dijie', 'gaya', 'gayi', 'gaye',
  'nikla', 'nikli', 'nikle', 'customer',
];
const _addWords = [
  'add', 'aid', 'ed', 'edd', 'ad', 'aaya', 'aaye', 'aayi', 'aai', 'aya', 'ayi', 'aye', 'jodo', 'jod', 'joddo',
  'dalo', 'daalo', 'daal', 'dal', 'rakho', 'received', 'receive', 'got', 'purchase', 'purchased', 'kharida',
  'kharide', 'kharidi', 'mangaya', 'mangwaya', 'plus', 'increase', 'badhao', 'badha',
];
const _undoWords = [
  'undo', 'andu', 'anadu', 'anado', 'undu', 'cancel', 'cancil', 'galti', 'galtee', 'mitao', 'mita', 'radd',
  'revert', 'wapas', 'vapas', 'pichla', 'pichhla', 'last',
];
const _stockQuestionWords = [
  'kitna', 'kitne', 'kitni', 'kitana', 'kitane', 'how', 'stock', 'bacha', 'bache', 'bachi', 'available',
  'check', 'batao', 'bata', 'balance', 'left', 'much', 'many',
];
const _priceWords = [
  'price', 'rate', 'mrp', 'daam', 'dam', 'keemat', 'kimat', 'qimat', 'cost', 'rupaye', 'rupay', 'rupees',
  'rupee', 'rupya', 'rs',
];
const _locateWords = ['kahan', 'kaha', 'kahaan', 'kidhar', 'where', 'rack', 'location', 'rakha', 'rakhi', 'shelf', 'khana'];
const _substituteWords = [
  'substitute', 'substitutes', 'alternative', 'alternate', 'badle', 'badla', 'badli', 'jagah', 'replacement',
  'similar', 'generic', 'salt', 'equivalent', 'option',
];
const _lowStockWords = ['low', 'khatam', 'khatm', 'short', 'shortage', 'order', 'mangana', 'mangwana', 'kam'];
const _expiryWords = ['expiry', 'expire', 'expired', 'expiring', 'ekspayar', 'ekspayri', 'ekspaayri', 'ekspayar', 'expair', 'expiri', 'ekspiri', 'date'];
const _listHintWords = ['list', 'kaun', 'kaunsa', 'kaunse', 'konsa', 'konse', 'kon', 'which', 'sab', 'saare', 'sare', 'soon', 'near', 'hone', 'wala', 'wali', 'wale', 'aane'];
const _damageWords = ['damage', 'damaged', 'toota', 'tuta', 'tooti', 'tuti', 'toot', 'phata', 'fata', 'phati', 'kharab', 'broken', 'leak', 'leaked', 'gira', 'giri'];
const _countWords = ['count', 'counting', 'ginti', 'galat', 'correction', 'correct', 'sahi', 'mismatch', 'missing', 'gum', 'chori', 'lost'];
const _adjustWords = ['adjust', 'adjustment', 'hatao', 'hata', 'nikalo', 'nikal', 'remove', 'minus', 'ghatao', 'ghata', 'kam', 'reduce', 'less', 'zyada', 'jyada', 'extra'];

/// Words that carry no meaning for the command.
const _fillers = [
  'karo', 'kar', 'kare', 'karna', 'karde', 'kardo', 'kijiye', 'kijie', 'kariye', 'please', 'plz', 'pls', 'ji',
  'bhai', 'bhaiya', 'sir', 'hai', 'hain', 'he', 'ka', 'ki', 'ke', 'ko', 'me', 'mein', 'main', 'se', 'the', 'a',
  'an', 'of', 'is', 'are', 'in', 'to', 'for', 'my', 'abhi', 'aur', 'and', 'also', 'bhi', 'ye', 'yeh', 'woh', 'vo',
  'iska', 'iski', 'iske', 'uska', 'maal', 'mal', 'dawai', 'dawa', 'davai', 'medicine', 'item', 'items', 'product',
  'hua', 'hui', 'hue', 'ho', 'hona', 'hoga', 'raha', 'rahi', 'rahe', 'chahiye', 'lo', 'le', 'lena', 'aaj',
  'today', 'ok', 'okay', 'haan', 'han', 'now', 'just', 'what', 'de', 'tha', 'thi', 'kya',
  'mg', 'milligram', 'gram', 'gm', 'unk', 'pe', 'par', 'on', 'from', 'with', 'by', 'it', 'out', 'si', 'sa',
  'same', 'theek', 'thik', 'accha', 'acha', 'achha', 'bas', 'kis', 'kab', 'when', 'koi', 'aur', 'dusra', 'doosra',
];

/// Verb stems after which "do" means "(please) do", not the number two:
/// "kar do", "de do", "daal do", "hata do".
const _doVerbs = [
  'kar', 'de', 'daal', 'dal', 'rakh', 'hata', 'mita', 'nikal', 'bata', 'likh', 'jod', 'ghata', 'bech', 'chadha',
  'badha', 'laga', 'bhej', 'chala', 'band', 'dikha',
];

Set<String> _fold(Iterable<String> words) => {for (final w in words) foldSpelling(w)};

final _sell = _fold(_sellWords);
final _add = _fold(_addWords);
final _undo = _fold(_undoWords);
final _stockQ = _fold(_stockQuestionWords);
final _price = _fold(_priceWords);
final _locate = _fold(_locateWords);
final _substitute = _fold(_substituteWords);
final _lowStock = _fold(_lowStockWords);
final _expiry = _fold(_expiryWords);
final _listHint = _fold(_listHintWords);
final _damage = _fold(_damageWords);
final _count = _fold(_countWords);
final _adjust = _fold(_adjustWords);
final _filler = _fold(_fillers);
final _doVerb = _fold(_doVerbs);

/// Unit words as the recognisers write them, including Devanagari spellings
/// of English units (स्ट्रिप -> "strip", टैबलेट -> "taiblet").
final Map<String, String> _units = () {
  final m = <String, String>{};
  for (final w in const [
    'tablet', 'tablets', 'tab', 'tabs', 'goli', 'goliyan', 'goliya', 'goliyaan', 'capsule', 'capsules', 'cap',
    'caps', 'kepsul', 'kaipsul', 'strip', 'strips', 'patta', 'patte', 'pattey', 'patti', 'pata', 'pate', 'patha',
    'box', 'boxes', 'dabba', 'dabbe', 'dibba', 'dibbe', 'dabbi', 'carton', 'packet', 'pack', 'bottle', 'bottles',
    'shishi', 'sheeshi', 'shishiyan', 'botal', 'bottal', 'piece', 'pieces', 'pc', 'pcs', 'nag', 'tube', 'tubes',
    'vial', 'vials', 'sachet', 'sachets', 'puri', 'pudiya', 'inhaler', 'inhalers',
  ]) {
    m[foldSpelling(w)] = canonicalUnit(w);
  }
  // Spellings that come out of the Hindi model / Devanagari.
  const extra = {
    'taiblet': 'tablet', 'teblet': 'tablet', 'tablet': 'tablet', 'tebalet': 'tablet', 'tabalet': 'tablet',
    'stirip': 'strip', 'istrip': 'strip', 'satrip': 'strip', 'istrips': 'strip', 'strep': 'strip',
    'baks': 'box', 'boks': 'box', 'baaks': 'box', 'botl': 'bottle', 'botal': 'bottle', 'paikat': 'box',
    'paiket': 'box', 'kaipsool': 'capsule', 'kepsool': 'capsule', 'tyub': 'tube', 'tyoob': 'tube',
  };
  for (final e in extra.entries) {
    m[foldSpelling(e.key)] = e.value;
  }
  return m;
}();

/// Canonical unit for a spoken word, or null.
String? spokenUnit(String word) => _units[foldSpelling(word)];

/// Every word the command grammar uses, in Latin, for an English speech model.
List<String> get commandWordsLatin => {
      ..._sellWords, ..._addWords, ..._undoWords, ..._stockQuestionWords, ..._priceWords, ..._locateWords,
      ..._substituteWords, ..._lowStockWords, ..._expiryWords, ..._listHintWords, ..._damageWords,
      ..._countWords, ..._adjustWords, 'karo', 'kar', 'do', 'hai', 'ka', 'ki', 'ke', 'tablet', 'tablets',
      'strip', 'strips', 'box', 'boxes', 'bottle', 'bottles', 'goli', 'patta', 'dabba', 'shishi', 'capsule',
      'capsules', 'tube', 'piece', 'pieces',
    }.toList();

/// Command words in Devanagari, for a Hindi speech model's vocabulary.
const commandWordsDevanagari = [
  'बेचा', 'बेची', 'बेचे', 'बिका', 'बिकी', 'दिया', 'दे', 'दो', 'गया', 'गई', 'आया', 'आई', 'आए', 'जोड़ो', 'डालो',
  'रखो', 'ऐड', 'एड', 'करो', 'कर', 'कितना', 'कितने', 'कितनी', 'है', 'हैं', 'का', 'की', 'के', 'कहाँ', 'कहां',
  'किधर', 'रैक', 'स्टॉक', 'स्टाक', 'बचा', 'बचे', 'दाम', 'रेट', 'कीमत', 'एमआरपी', 'प्राइस', 'रुपये', 'बदले', 'जगह',
  'सब्सटीट्यूट', 'ऑल्टरनेटिव', 'जैसा', 'साल्ट', 'खत्म', 'ख़त्म', 'कम', 'लो', 'एक्सपायरी', 'एक्सपायर', 'लिस्ट',
  'कौन', 'कौनसा', 'वाला', 'वाली', 'टूटा', 'टूटी', 'खराब', 'ख़राब', 'डैमेज', 'हटाओ', 'निकालो', 'गिनती', 'गलत',
  'ग़लत', 'सही', 'अनडू', 'कैंसल', 'गलती', 'ग़लती', 'पिछला', 'वापस', 'गोली', 'पत्ता', 'पत्ते', 'डब्बा', 'डिब्बा',
  'शीशी', 'बोतल', 'टैबलेट', 'स्ट्रिप', 'बॉक्स', 'कैप्सूल', 'ट्यूब', 'पीस',
];

// ---------------------------------------------------------------- parser

class VoiceIntentParser {
  const VoiceIntentParser();

  ParsedCommand parse(String transcript) {
    final latin = devanagariToLatin(transcript);
    final norm = normalizeText(latin);
    final tokens = norm.isEmpty ? <String>[] : norm.split(' ');
    final folded = [for (final t in tokens) foldSpelling(t)];
    final used = List<bool>.filled(tokens.length, false);

    // 1. "kar do", "de do": "do" is a verb ending there, not the number 2.
    for (var i = 1; i < tokens.length; i++) {
      if (tokens[i] == 'do' && _doVerb.contains(folded[i - 1])) {
        used[i] = true;
        used[i - 1] = true;
      }
    }

    // 2. Numbers and units. Quantity = number right before a unit.
    final spans = [
      for (final s in findNumbers(tokens))
        if (!used.sublist(s.start, s.end).any((u) => u)) s,
    ];
    SpokenQty? qty;
    String? unit;
    for (final s in spans) {
      if (s.end < tokens.length && !used[s.end]) {
        final u = spokenUnit(tokens[s.end]);
        if (u != null) {
          qty = s.value;
          unit = u;
          for (var i = s.start; i <= s.end; i++) {
            used[i] = true;
          }
          break;
        }
      }
    }
    // A unit without a number before it ("patta Dolo becha") means one.
    if (unit == null) {
      for (var i = 0; i < tokens.length; i++) {
        if (used[i]) continue;
        final u = spokenUnit(tokens[i]);
        if (u != null) {
          unit = u;
          used[i] = true;
          break;
        }
      }
    }

    // 3. Keywords.
    bool has(Set<String> set) {
      for (var i = 0; i < tokens.length; i++) {
        if (!used[i] && set.contains(folded[i])) return true;
      }
      return false;
    }

    void consume(Set<String> set) {
      for (var i = 0; i < tokens.length; i++) {
        if (!used[i] && set.contains(folded[i])) used[i] = true;
      }
    }

    final hasSell = has(_sell);
    final hasAdd = has(_add);
    final hasUndo = has(_undo);
    final hasPrice = has(_price) || _kitneKa(tokens, used);
    final hasLocate = has(_locate);
    final hasSubstitute = has(_substitute) || _phrase(norm, const ['same salt', 'koi aur', 'dusra koi', 'doosra koi', 'iski jagah']);
    final hasExpiry = has(_expiry);
    final hasListHint = has(_listHint);
    final hasDamage = has(_damage);
    final hasCount = has(_count);
    final hasAdjust = has(_adjust) || hasDamage || hasCount;
    final hasQuestion = has(_stockQ);
    final hasLowStock = _phrase(norm, const ['low stock', 'kam stock', 'stock kam', 'kya khatam', 'khatam ho', 'short hai', 'order list', 'kya mangana', 'kya mangwana', 'kam hai', 'kya kam', 'out of stock']) ||
        (has(_lowStock) && !hasAdd && !hasSell && !hasDamage);

    // Tokens left after removing every keyword and filler = medicine name.
    final allKeywords = {
      ..._sell, ..._add, ..._undo, ..._price, ..._locate, ..._substitute, ..._expiry, ..._listHint, ..._damage,
      ..._count, ..._adjust, ..._stockQ, ..._lowStock, ..._filler,
    };
    final leftover = <int>[];
    for (var i = 0; i < tokens.length; i++) {
      if (used[i]) continue;
      if (allKeywords.contains(folded[i])) continue;
      leftover.add(i);
    }

    // 4. Numbers not used as the quantity: right after a name word they are
    // the strength ("Dolo 650"); otherwise the first one is the quantity
    // ("Dolo 650 das add karo" -> 650 strength, 10 quantity).
    final productTokens = <String>[];
    final leftoverSet = leftover.toSet();
    for (final s in spans) {
      if (used[s.start]) continue;
      final prev = s.start - 1;
      final afterName = prev >= 0 && leftoverSet.contains(prev) && findNumbers([tokens[prev]]).isEmpty;
      if (!afterName && qty == null && s.value.num > 0) {
        qty = s.value;
        for (var i = s.start; i < s.end; i++) {
          used[i] = true;
        }
        leftoverSet.removeAll([for (var i = s.start; i < s.end; i++) i]);
      } else if (afterName) {
        // Keep only digit-form strengths in the name ("six fifty" -> "650").
        for (var i = s.start; i < s.end; i++) {
          leftoverSet.remove(i);
        }
        leftoverSet.add(s.start);
        tokens[s.start] = s.value.isWhole ? '${s.value.whole}' : tokens[s.start];
      }
    }
    for (var i = 0; i < tokens.length; i++) {
      if (leftoverSet.contains(i) && !used[i]) productTokens.add(tokens[i]);
    }
    final hasProduct = productTokens.any((t) => findNumbers([t]).isEmpty);

    // 5. Intent, most specific first.
    VoiceIntent intent;
    AdjustReason? reason;
    var sign = -1;
    String? problem;
    if (hasUndo && !hasProduct && !hasSubstitute) {
      intent = VoiceIntent.undoLast;
    } else if (hasPrice && hasProduct) {
      intent = VoiceIntent.priceOf;
    } else if (hasSubstitute) {
      intent = VoiceIntent.substitutes;
    } else if (hasLocate && hasProduct && !hasAdd && !hasSell) {
      intent = VoiceIntent.locate;
    } else if (hasExpiry && !hasProduct && (hasListHint || hasQuestion || qty == null)) {
      intent = VoiceIntent.expiringList;
    } else if (hasLowStock && !hasProduct) {
      intent = VoiceIntent.lowStockList;
    } else if (hasAdjust && hasProduct && (hasDamage || hasCount || (hasExpiry && qty != null) || has(_adjust) && !hasAdd && !hasSell)) {
      intent = VoiceIntent.adjust;
      if (hasDamage) {
        reason = AdjustReason.damage;
      } else if (hasExpiry) {
        reason = AdjustReason.expiry;
      } else if (hasCount) {
        reason = AdjustReason.countCorrection;
      } else {
        reason = AdjustReason.other;
      }
      if (_phrase(norm, const ['zyada', 'jyada', 'extra', 'badhao', 'plus', 'more', 'add']) &&
          !hasDamage && !hasExpiry) {
        sign = 1;
      }
    } else if (hasAdd && hasSell) {
      intent = VoiceIntent.unknown;
      problem = 'Heard both "add" and "sold". Please say it again.';
    } else if (hasAdd) {
      intent = VoiceIntent.addStock;
    } else if (hasSell) {
      intent = (hasQuestion && qty == null) ? VoiceIntent.stockOf : VoiceIntent.sell;
    } else if (hasProduct && (hasQuestion || hasExpiry)) {
      intent = VoiceIntent.stockOf;
    } else if (hasProduct && qty == null && unit == null) {
      // Just a name: show its stock (read-only, safe).
      intent = VoiceIntent.stockOf;
    } else {
      intent = VoiceIntent.unknown;
      problem = hasProduct
          ? 'Say what to do: add, sold, or how many.'
          : 'Sorry, I did not catch a medicine name.';
    }
    if (intent.needsProduct && !hasProduct && problem == null) {
      problem = 'Which medicine?';
    }
    consume(allKeywords);

    return ParsedCommand(
      transcript: transcript,
      normalized: norm,
      intent: intent,
      qty: qty,
      unit: unit,
      productTokens: productTokens,
      adjustReason: reason,
      adjustSign: sign,
      problem: problem,
    );
  }

  static bool _phrase(String norm, List<String> phrases) {
    final padded = ' $norm ';
    for (final p in phrases) {
      if (padded.contains(' $p ')) return true;
    }
    return false;
  }

  /// "kitne ka", "kitne ki", "kitne rupaye": price, not stock.
  static bool _kitneKa(List<String> tokens, List<bool> used) {
    for (var i = 0; i + 1 < tokens.length; i++) {
      final a = foldSpelling(tokens[i]);
      if ((a == 'kitne' || a == 'kitna' || a == 'kitani' || a == 'kitni' || a == 'kitane') &&
          const {'ka', 'ki', 'ke', 'rupaye', 'rupay', 'rupees', 'rs'}.contains(tokens[i + 1])) {
        return true;
      }
      if (tokens[i] == 'how' && tokens[i + 1] == 'much' && i + 2 < tokens.length &&
          const {'is', 'does', 'for', 'cost', 'price'}.contains(tokens[i + 2])) {
        return true;
      }
    }
    return false;
  }
}
