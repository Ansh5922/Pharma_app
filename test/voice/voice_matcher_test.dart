import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:chemist_voice/features/inventory/domain/product_search.dart';
import 'package:chemist_voice/features/voice/domain/voice_intent.dart';
import 'package:chemist_voice/features/voice/domain/voice_matcher.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final rows = (jsonDecode(File('assets/seed/medicines.json').readAsStringSync())['rows'] as List);
  List<ProductSearchEntry> catalogue({Map<String, int> sales = const {}}) => [
        for (var i = 0; i < rows.length; i++)
          ProductSearchEntry(
            id: i + 1,
            name: rows[i][0] as String,
            strength: rows[i][1] as String,
            form: rows[i][2] as String,
            composition: rows[i][3] as String,
            saleCount: sales['${rows[i][0]} ${rows[i][1]}'.trim().toLowerCase()] ?? 0,
          ),
      ];
  final matcher = VoiceProductMatcher(catalogue());
  const parser = VoiceIntentParser();

  VoiceMatchResult heard(String phrase, [VoiceProductMatcher? m]) =>
      (m ?? matcher).match(parser.parse(phrase).productTokens);

  test('phonetic key groups sound-alikes', () {
    expect(phoneticKey('crocin'), phoneticKey('krosin'));
    expect(phoneticKey('combiflam'), phoneticKey('kombiphlem'));
    expect(phoneticKey('azithral'), phoneticKey('ajithral'));
    expect(phoneticKey('dolo'), isNot(phoneticKey('calpol')));
  });

  test('clear, complete names are confident', () {
    for (final (phrase, expected) in [
      ('Dolo 650 das patta add karo', 'dolo 650'),
      ('do goli Dolo 650 becha', 'dolo 650'),
      ('ek dabba Combiflam aaya', 'combiflam'),
      ('Pan 40 kitna hai', 'pan 40'),
      ('sold 2 tablets Azithral 500', 'azithral 500'),
    ]) {
      final r = heard(phrase);
      expect(r.best?.entry.norm, expected, reason: '$phrase -> ${r.candidates}');
      expect(r.isConfident, isTrue, reason: '$phrase -> ${r.candidates}');
    }
  });

  test('Hindi-script recogniser output still finds the product', () {
    for (final (phrase, expected) in [
      ('दो गोली डोलो 650 बेचा', 'dolo 650'),
      ('एक डब्बा कॉम्बिफ्लेम आया', 'combiflam'),
      ('पैन 40 कितना है', 'pan 40'),
    ]) {
      final r = heard(phrase);
      expect(r.best?.entry.norm, expected, reason: '$phrase -> ${r.candidates}');
    }
  });

  test('misheard spellings rank the right product first', () {
    for (final (phrase, expected) in [
      ('kombiflam', 'combiflam'),
      ('krosin 650', 'crocin 650'),
      ('azitral 500', 'azithral 500'),
      ('combi flam', 'combiflam'),
      ('montair lc', 'montair lc'),
      ('thyronorm 50', 'thyronorm 50'),
    ]) {
      final r = matcher.match(phrase.split(' '));
      expect(r.best?.entry.norm, expected, reason: '$phrase -> ${r.candidates}');
    }
  });

  test('an incomplete name with several variants is NOT confident (app asks)', () {
    final r = heard('do goli Crocin becha'); // Crocin 650? Crocin Advance 500? Pain Relief?
    expect(r.isConfident, isFalse, reason: '${r.candidates}');
    expect(r.candidates.length, 3);
    expect(r.candidates.every((c) => c.entry.norm.startsWith('crocin')), isTrue, reason: '${r.candidates}');
  });

  test('a wrong strength is not confidently matched', () {
    final r = heard('Dolo 500 becha');
    expect(r.isConfident, isFalse, reason: '${r.candidates}');
  });

  test('gibberish matches nothing confidently', () {
    for (final phrase in ['xyzzy', 'blorp 77', 'namaste']) {
      expect(matcher.match(phrase.split(' ')).isConfident, isFalse, reason: phrase);
    }
  });

  test('a learned alias wins and is confident', () {
    final crocin650 = catalogue().firstWhere((e) => e.norm == 'crocin 650').id;
    final m = VoiceProductMatcher(catalogue(), aliases: {'kosin': crocin650});
    final r = m.match(['kosin']);
    expect(r.best?.entry.norm, 'crocin 650');
    expect(r.best?.viaAlias, isTrue);
    expect(r.isConfident, isTrue);
  });

  test('sales frequency breaks near-ties', () {
    final busy = VoiceProductMatcher(catalogue(sales: {'pan 40': 400}));
    final r = busy.match(['pan']);
    expect(r.best?.entry.norm, 'pan 40', reason: '${r.candidates}');
  });

  test('matching 5,000 products stays fast', () {
    final rnd = Random(7);
    const syll = ['do', 'lo', 'cro', 'cin', 'pan', 'ta', 'zi', 'mox', 'fla', 'met', 'ra', 'vi', 'sul', 'ten'];
    final big = [
      for (var i = 0; i < 5000; i++)
        ProductSearchEntry(
          id: i + 1,
          name: List.generate(2 + rnd.nextInt(2), (_) => syll[rnd.nextInt(syll.length)]).join(),
          strength: '${[10, 20, 40, 250, 500, 650][rnd.nextInt(6)]}',
          form: 'tablet',
          composition: '',
        ),
    ];
    final m = VoiceProductMatcher(big);
    final sw = Stopwatch()..start();
    for (var i = 0; i < 20; i++) {
      m.match(['crocin', '500']);
    }
    final ms = sw.elapsedMilliseconds / 20;
    // ignore: avoid_print
    print('voice match, 5000 products: ${ms.toStringAsFixed(1)} ms (host)');
    expect(ms, lessThan(150));
  });
}
