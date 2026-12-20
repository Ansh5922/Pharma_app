import 'package:chemist_voice/core/db/enums.dart';
import 'package:chemist_voice/features/voice/domain/voice_intent.dart';
import 'package:chemist_voice/features/voice/domain/voice_numbers.dart';
import 'package:flutter_test/flutter_test.dart';

/// (phrase, intent, qty, unit, product words)
typedef Case = (String, VoiceIntent, String?, String?, String);

const parser = VoiceIntentParser();

void check(List<Case> cases) {
  for (final (phrase, intent, qty, unit, product) in cases) {
    final p = parser.parse(phrase);
    expect(p.intent, intent, reason: '"$phrase" -> $p');
    expect(p.qty?.toString(), qty, reason: '"$phrase" qty -> $p');
    expect(p.unit, unit, reason: '"$phrase" unit -> $p');
    expect(p.productPhrase, product, reason: '"$phrase" product -> $p');
  }
}

void main() {
  const add = VoiceIntent.addStock, sell = VoiceIntent.sell, stock = VoiceIntent.stockOf;

  group('spec examples', () {
    test('the eight phrases from the brief', () {
      check([
        ('Dolo 650 das patta add karo', add, '10', 'strip', 'dolo 650'),
        ('add 10 strips Dolo 650', add, '10', 'strip', 'dolo 650'),
        ('do goli Crocin becha', sell, '2', 'tablet', 'crocin'),
        ('sold 2 tablets Crocin', sell, '2', 'tablet', 'crocin'),
        ('Pan 40 kitna hai', stock, null, null, 'pan 40'),
        ('ek dabba Combiflam aaya', add, '1', 'box', 'combiflam'),
        ('do goli Dolo 650 becha', sell, '2', 'tablet', 'dolo 650'),
        ('undo', VoiceIntent.undoLast, null, null, ''),
      ]);
    });
  });

  group('ADD_STOCK', () {
    test('Hindi, English, mixed, any order', () {
      check([
        ('Crocin ke paanch patte aaye', add, '5', 'strip', 'crocin'),
        ('teen dabba Azithral aaya hai', add, '3', 'box', 'azithral'),
        ('Augmentin 625 do box add kar do', add, '2', 'box', 'augmentin 625'),
        ('add five strips of Pan D', add, '5', 'strip', 'pan d'),
        ('stock me 20 patta Dolo jodo', add, '20', 'strip', 'dolo'),
        ('Benadryl ki do shishi aayi', add, '2', 'bottle', 'benadryl'),
        ('received twelve bottles Ascoril', add, '12', 'bottle', 'ascoril'),
        ('Shelcal 500 pandrah patta daalo', add, '15', 'strip', 'shelcal 500'),
        ('ek sau goli Metformin add karo', add, '100', 'tablet', 'metformin'),
        ('dedh sau tablet Calpol aaya', add, '150', 'tablet', 'calpol'),
        ('add twenty five tablets Telma 40', add, '25', 'tablet', 'telma 40'),
        ('Thyronorm 50 ek bottle add', add, '1', 'bottle', 'thyronorm 50'),
        ('Volini tube do add karo', add, '2', 'tube', 'volini'),
        ('Dolo 650 das add karo', add, '10', null, 'dolo 650'),
        ('saadhe teen patta Dolo aaya', add, '3½', 'strip', 'dolo'),
        ('Crocin ek patta kharida', add, '1', 'strip', 'crocin'),
        ('add one box Montair LC', add, '1', 'box', 'montair lc'),
        ('chalis goli Ecosprin 75 aayi', add, '40', 'tablet', 'ecosprin 75'),
      ]);
    });
  });

  group('SELL', () {
    test('Hindi, English, mixed, any order', () {
      check([
        ('ek patta Dolo becha', sell, '1', 'strip', 'dolo'),
        ('Crocin do patta bik gaya', sell, '2', 'strip', 'crocin'),
        ('teen goli Combiflam di', sell, '3', 'tablet', 'combiflam'),
        ('sold one strip Pan 40', sell, '1', 'strip', 'pan 40'),
        ('sell 7 tablets Dolo 650', sell, '7', 'tablet', 'dolo 650'),
        ('aadha patta Allegra becha', sell, '½', 'strip', 'allegra'),
        ('dhai patta Dolo becha', sell, '2½', 'strip', 'dolo'),
        ('Azithral 500 ek strip sold', sell, '1', 'strip', 'azithral 500'),
        ('char capsule Becosules becha', sell, '4', 'capsule', 'becosules'),
        ('ek shishi Benadryl customer ko di', sell, '1', 'bottle', 'benadryl'),
        ('Montair LC do patte bik gaye', sell, '2', 'strip', 'montair lc'),
        ('six tablets Crocin Advance sold', sell, '6', 'tablet', 'crocin advance'),
        ('Dolo ka ek patta de diya', sell, '1', 'strip', 'dolo'),
        ('chhe goli Metformin 500 becha', sell, '6', 'tablet', 'metformin 500'),
        ('Pan D patta becha', sell, null, 'strip', 'pan d'),
        ('Crocin becha', sell, null, null, 'crocin'),
        ('two and a half strips Dolo sold', sell, '2½', 'strip', 'dolo'),
        ('dedh patta Crocin becha', sell, '1½', 'strip', 'crocin'),
      ]);
    });

    test('Devanagari straight from a Hindi recogniser', () {
      check([
        ('दो गोली डोलो बेचा', sell, '2', 'tablet', 'dolo'),
        ('एक पत्ता क्रोसिन बेचा', sell, '1', 'strip', 'krosin'),
        ('दस पत्ता डोलो ऐड करो', add, '10', 'strip', 'dolo'),
        ('पैन 40 कितना है', stock, null, null, 'pain 40'),
        ('एक डब्बा कॉम्बिफ्लेम आया', add, '1', 'box', 'kombiphlem'),
        ('डोलो छह सौ पचास तीन पत्ता बेचा', sell, '3', 'strip', 'dolo 650'),
      ]);
    });
  });

  group('ADJUST', () {
    test('needs a reason; removal by default', () {
      for (final (phrase, reason, qty, product) in [
        ('Dolo ka ek patta toota hai', AdjustReason.damage, '1', 'dolo'),
        ('do goli Crocin damage', AdjustReason.damage, '2', 'crocin'),
        ('Benadryl ek bottle kharab', AdjustReason.damage, '1', 'benadryl'),
        ('teen patta Pan 40 expire ho gaya hatao', AdjustReason.expiry, '3', 'pan 40'),
        ('Combiflam count galat hai do patta kam karo', AdjustReason.countCorrection, '2', 'combiflam'),
        ('remove 4 tablets Dolo damaged', AdjustReason.damage, '4', 'dolo'),
      ]) {
        final p = parser.parse(phrase);
        expect(p.intent, VoiceIntent.adjust, reason: '"$phrase" -> $p');
        expect(p.adjustReason, reason, reason: phrase);
        expect(p.adjustSign, -1, reason: phrase);
        expect(p.qty?.toString(), qty, reason: phrase);
        expect(p.productPhrase, product, reason: phrase);
      }
    });

    test('count correction upwards', () {
      final p = parser.parse('Dolo ginti galat hai do patta zyada hai');
      expect(p.intent, VoiceIntent.adjust);
      expect(p.adjustReason, AdjustReason.countCorrection);
      expect(p.adjustSign, 1);
    });
  });

  group('UNDO_LAST', () {
    test('variants', () {
      for (final phrase in ['undo', 'undo karo', 'Undo kar do', 'cancel karo', 'galti ho gayi', 'pichla wapas lo', 'अनडू करो', 'last wala cancel']) {
        expect(parser.parse(phrase).intent, VoiceIntent.undoLast, reason: phrase);
      }
    });
  });

  group('voice search (read-only)', () {
    test('STOCK_OF', () {
      check([
        ('Pan 40 kitna hai', stock, null, null, 'pan 40'),
        ('Dolo kitne patte bache hain', stock, null, 'strip', 'dolo'),
        ('how many strips of Crocin', stock, null, 'strip', 'crocin'),
        ('stock of Azithral 500', stock, null, null, 'azithral 500'),
        ('Combiflam hai kya', stock, null, null, 'combiflam'),
        ('Dolo 650', stock, null, null, 'dolo 650'),
        ('Thyronorm ka stock batao', stock, null, null, 'thyronorm'),
        ('Benadryl kitni shishi hai', stock, null, 'bottle', 'benadryl'),
        ('Dolo ki expiry kab hai', stock, null, null, 'dolo'),
      ]);
    });

    test('LOCATE', () {
      for (final (phrase, product) in [
        ('Dolo kahan rakha hai', 'dolo'),
        ('where is Pan 40', 'pan 40'),
        ('Crocin kis rack me hai', 'crocin'),
        ('Combiflam kidhar hai', 'combiflam'),
        ('Benadryl ka rack', 'benadryl'),
      ]) {
        final p = parser.parse(phrase);
        expect(p.intent, VoiceIntent.locate, reason: '"$phrase" -> $p');
        expect(p.productPhrase, product, reason: phrase);
      }
    });

    test('SUBSTITUTES', () {
      for (final (phrase, product) in [
        ('Dolo ka substitute', 'dolo'),
        ('Pan 40 ki jagah kya de', 'pan 40'),
        ('alternative for Crocin', 'crocin'),
        ('Combiflam ke badle kya hai', 'combiflam'),
        ('Azithral same salt', 'azithral'),
        ('paracetamol ka koi aur', 'paracetamol'),
      ]) {
        final p = parser.parse(phrase);
        expect(p.intent, VoiceIntent.substitutes, reason: '"$phrase" -> $p');
        expect(p.productPhrase, product, reason: phrase);
      }
    });

    test('PRICE_OF', () {
      for (final (phrase, product) in [
        ('Dolo ka rate kya hai', 'dolo'),
        ('Pan 40 kitne ka hai', 'pan 40'),
        ('price of Crocin', 'crocin'),
        ('Combiflam ka MRP batao', 'combiflam'),
        ('Azithral 500 ka daam', 'azithral 500'),
        ('how much is Benadryl', 'benadryl'),
        ('Dolo ek patta kitne ka', 'dolo'),
      ]) {
        final p = parser.parse(phrase);
        expect(p.intent, VoiceIntent.priceOf, reason: '"$phrase" -> $p');
        expect(p.productPhrase, product, reason: phrase);
      }
    });

    test('LOW_STOCK_LIST', () {
      for (final phrase in ['low stock', 'kya kya khatam hai', 'kya kam hai', 'order list batao', 'kya mangana hai', 'stock kam wali list', 'out of stock']) {
        expect(parser.parse(phrase).intent, VoiceIntent.lowStockList, reason: phrase);
      }
    });

    test('EXPIRING_LIST', () {
      for (final phrase in ['expiry list', 'kaun si dawai expire hone wali hai', 'expiring soon', 'kya expire ho raha hai', 'एक्सपायरी लिस्ट']) {
        expect(parser.parse(phrase).intent, VoiceIntent.expiringList, reason: phrase);
      }
    });
  });

  group('unclear input is never guessed', () {
    test('no medicine, or add and sell together', () {
      expect(parser.parse('das patta add karo').problem, 'Which medicine?');
      expect(parser.parse('Dolo add karo becha').intent, VoiceIntent.unknown);
      expect(parser.parse('').intent, VoiceIntent.unknown);
      expect(parser.parse('haan theek hai').intent, VoiceIntent.unknown);
    });
  });

  group('numbers', () {
    String n(String s) => findNumbers(s.split(' ')).map((e) => e.value.toString()).join(',');
    test('Hindi, English, halves, hundreds, strength style', () {
      expect(n('ek do teen chaar paanch'), '1,2,3,4,5');
      expect(n('saat saath aath'), '7,60,8');
      expect(n('do sau'), '200');
      expect(n('ek sau bees'), '120');
      expect(n('dhai sau'), '250');
      expect(n('sau'), '100');
      expect(n('one hundred and twenty'), '120');
      expect(n('twenty five'), '25');
      expect(n('six fifty'), '650');
      expect(n('one and a half'), '1½');
      expect(n('aadha'), '½');
      expect(n('saadhe teen'), '3½');
      expect(n('2.5'), '2½');
      expect(n('nabbe'), '90');
      expect(n('pachpan'), '55');
    });

    test('every Hindi number 1..100 written in Devanagari parses back', () {
      final words = hindiNumberWordsDevanagari.take(100).toList();
      for (var i = 0; i < words.length; i++) {
        final spans = findNumbers([parserNormalise(words[i])]);
        expect(spans.single.value.whole, i + 1, reason: words[i]);
      }
    });

    test('a fraction of a pack that is not a whole number of tablets is rejected', () {
      expect(const SpokenQty(3, 2).toBase(15), isNull); // 1.5 strips of 15
      expect(const SpokenQty(3, 2).toBase(10), 15);
    });
  });
}

String parserNormalise(String deva) => parser.parse(deva).normalized;
