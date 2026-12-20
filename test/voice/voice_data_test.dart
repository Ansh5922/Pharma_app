import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/features/inventory/data/product_repository.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/inventory/domain/product_search.dart';
import 'package:chemist_voice/features/voice/data/speech_engine.dart';
import 'package:chemist_voice/features/voice/data/voice_actions.dart';
import 'package:chemist_voice/features/voice/data/voice_repository.dart';
import 'package:chemist_voice/features/voice/domain/audio.dart';
import 'package:chemist_voice/features/voice/domain/voice_intent.dart';
import 'package:chemist_voice/features/voice/domain/voice_interpreter.dart';
import 'package:chemist_voice/features/voice/domain/voice_matcher.dart';
import 'package:chemist_voice/features/voice/domain/voice_settings.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

Int16List tone(int ms, double amplitude, {int hz = 300}) {
  final n = 16 * ms;
  return Int16List.fromList([
    for (var i = 0; i < n; i++) (amplitude * 32767 * sin(2 * pi * hz * i / 16000)).round(),
  ]);
}

List<VadEvent> runVad(Vad vad, Int16List pcm) {
  final events = <VadEvent>[];
  for (var o = 0; o + kFrameSamples <= pcm.length; o += kFrameSamples) {
    final e = vad.add(Int16List.sublistView(pcm, o, o + kFrameSamples));
    if (e != null) events.add(e);
  }
  return events;
}

Int16List concat(List<Int16List> parts) {
  final b = BytesBuilder();
  for (final p in parts) {
    b.add(p.buffer.asUint8List(p.offsetInBytes, p.lengthInBytes));
  }
  return b.takeBytes().buffer.asInt16List();
}

void main() {
  group('voice activity detection', () {
    test('speech after background noise starts and ends', () {
      final rnd = Random(1);
      final noise = Int16List.fromList(List.generate(16 * 600, (_) => rnd.nextInt(400) - 200));
      final pcm = concat([noise, tone(900, 0.3), noise, noise]);
      expect(runVad(Vad(), pcm), [VadEvent.speechStart, VadEvent.speechEnd]);
    });

    test('steady loud fan noise is not speech', () {
      final rnd = Random(2);
      final fan = Int16List.fromList(List.generate(16 * 5200, (_) => rnd.nextInt(6000) - 3000));
      expect(runVad(Vad(), fan), [VadEvent.noSpeech]);
    });

    test('silence times out', () {
      expect(runVad(Vad(), Int16List(16 * 5100)), [VadEvent.noSpeech]);
    });

    test('long speech is cut at the maximum', () {
      final pcm = concat([Int16List(16 * 300), tone(9000, 0.3)]);
      expect(runVad(Vad(), pcm), [VadEvent.speechStart, VadEvent.maxLength]);
    });

    test('frame splitter keeps partial frames for the next chunk', () {
      final s = FrameSplitter();
      expect(s.add(Uint8List(kFrameBytes + 10)).length, 1);
      expect(s.add(Uint8List(kFrameBytes - 10)).length, 1);
    });
  });

  group('audio clip', () {
    test('mu-law round trip stays close', () {
      for (final v in [0, 100, -100, 1000, -5000, 20000, -32768, 32767]) {
        final back = mulawToLinear(linearToMulaw(v));
        expect((back - v).abs(), lessThanOrEqualTo(max(16, v.abs() ~/ 16)), reason: '$v -> $back');
      }
    });

    test('10 s clip is a valid small mu-law WAV', () {
      final wav = encodeMulawWav(tone(10000, 0.2));
      final h = ByteData.sublistView(wav);
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(h.getUint32(4, Endian.little), wav.length - 8);
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
      expect(h.getUint16(20, Endian.little), 7, reason: 'mu-law');
      expect(h.getUint32(24, Endian.little), 8000);
      expect(String.fromCharCodes(wav.sublist(50, 54)), 'data');
      expect(h.getUint32(54, Endian.little), 80000);
      expect(wav.length, lessThan(81 * 1024));
    });

    test('odd sample count is padded to a whole RIFF chunk', () {
      final wav = encodeMulawWav(Int16List(6)); // 3 output samples
      expect(wav.length.isEven, isTrue);
      expect(ByteData.sublistView(wav).getUint32(4, Endian.little), wav.length - 8);
    });

    test('clips older than 90 days are purged, newer kept', () async {
      final dir = await Directory.systemTemp.createTemp('clips');
      addTearDown(() => dir.delete(recursive: true));
      final old = File('${dir.path}/voice_1.wav')..writeAsBytesSync([1]);
      final fresh = File('${dir.path}/voice_2.wav')..writeAsBytesSync([1]);
      final other = File('${dir.path}/notes.txt')..writeAsBytesSync([1]);
      final now = DateTime.now();
      old.setLastModifiedSync(now.subtract(const Duration(days: 91)));
      fresh.setLastModifiedSync(now.subtract(const Duration(days: 89)));
      other.setLastModifiedSync(now.subtract(const Duration(days: 200)));
      expect(await purgeOldClips(dir, now: now), 1);
      expect(old.existsSync(), isFalse);
      expect(fresh.existsSync(), isTrue);
      expect(other.existsSync(), isTrue);
    });

    test('purge on a missing folder is harmless', () async {
      expect(await purgeOldClips(Directory('${Directory.systemTemp.path}/no_such_dir_xyz')), 0);
    });
  });

  group('quantity rules', () {
    const parser = VoiceIntentParser();
    final pack = PackUnits.standard(base: 'tablet', perStrip: 10, stripsPerBox: 10);

    QtyResolution q(String s) => resolveQty(parser.parse(s), pack);

    test('units map to base units', () {
      expect(q('dolo das patta aaya').qtyBase, 100);
      expect(q('dolo do dabba aaya').qtyBase, 200);
      expect(q('dolo paanch goli becha').qtyBase, 5);
      expect(q('dolo dedh patta becha').qtyBase, 15);
      expect(q('dolo dedh patta becha').label, '1½ strips');
    });

    test('missing quantity is 1 of the usual pack, and not explicit', () {
      final r = q('dolo becha');
      expect(r.qtyBase, 10);
      expect(r.isExplicit, isFalse);
    });

    test('a pack this medicine does not have is a problem', () {
      expect(q('dolo do shishi aaya').problem, contains('bottles'));
      expect(q('dolo do shishi aaya').qtyBase, isNull);
    });

    test('half a tablet cannot be stocked', () {
      expect(q('dolo aadhi goli becha').qtyBase, isNull);
    });

    test('auto-apply needs confidence, a said quantity and unit, and a sure recogniser', () {
      final e = ProductSearchEntry(id: 1, name: 'Dolo', strength: '650', form: 'tablet', composition: '');
      final m = VoiceProductMatcher([e, ProductSearchEntry(id: 2, name: 'Azee', strength: '500', form: 'tablet', composition: '')]);
      const vi = VoiceInterpreter();
      final i = vi.interpret('dolo 650 das patta aaya', m);
      final qr = resolveQty(i.command, pack);
      expect(VoiceInterpreter.canAutoApply(i, qr), isTrue);
      expect(VoiceInterpreter.canAutoApply(i, qr, asrConfidence: 0.3), isFalse);
      final noUnit = vi.interpret('dolo 650 das aaya', m);
      expect(VoiceInterpreter.canAutoApply(noUnit, resolveQty(noUnit.command, pack)), isFalse);
      final ask = vi.interpret('dolo 650 kitna hai', m);
      expect(VoiceInterpreter.canAutoApply(ask, resolveQty(ask.command, pack)), isFalse);
    });

    test('a bill on screen turns "name + quantity" into a sale', () {
      final e = ProductSearchEntry(id: 1, name: 'Dolo', strength: '650', form: 'tablet', composition: '');
      final m = VoiceProductMatcher([e]);
      const vi = VoiceInterpreter();
      expect(vi.interpret('dolo 650 do patta', m).command.intent, VoiceIntent.unknown);
      expect(vi.interpret('dolo 650 do patta', m, billOpen: true).command.intent, VoiceIntent.sell);
      expect(vi.interpret('dolo 650', m, billOpen: true).command.intent, VoiceIntent.stockOf);
    });
  });

  group('voice repository', () {
    late TestEnv env;
    late VoiceRepository repo;
    late int dolo;

    setUp(() async {
      env = await TestEnv.create();
      repo = VoiceRepository(env.db, ProductRepository(env.db, env.inv.actor), env.inv.actor, clock: () => testToday);
      dolo = await env.product('Dolo', strength: '650');
    });
    tearDown(() => env.close());

    test('settings round trip and survive bad JSON', () async {
      expect((await repo.settings()).engine, SpeechEngineId.vosk);
      await repo.saveSettings(const VoiceSettings(language: VoiceLanguage.english, readBack: false, shopMode: true));
      final s = await repo.settings();
      expect(s.language, VoiceLanguage.english);
      expect(s.readBack, isFalse);
      expect(s.shopMode, isTrue);
      await env.db.putSetting(kSettingVoice, '{not json');
      expect((await repo.settings()).readBack, isTrue);
    });

    test('aliases are normalised, re-teaching updates and counts, every change is audited', () async {
      final other = await env.product('Dolonex', strength: '20');
      await repo.learnAlias('डोलो', dolo);
      expect(await repo.aliases(), {'dolo': dolo});
      await repo.learnAlias('  DOLO ', other);
      final rows = await env.db.select(env.db.voiceAliases).get();
      expect(rows.single.productId, other);
      expect(rows.single.hits, 1);
      final audit = await (env.db.select(env.db.auditLog)..where((a) => a.action.equals('voice.alias'))).get();
      expect(audit.length, 2);
      expect(audit.last.beforeJson, contains('"productId":$dolo'));
    });

    test('vocabulary has commands, numbers, Devanagari and product names', () async {
      await repo.learnAlias('kosin', dolo);
      final index = await ProductRepository(env.db, env.inv.actor).loadSearchIndex();
      final hi = await repo.vocabulary(VoiceLanguage.hindi, index);
      expect(hi, containsAll(['dolo', 'aaya', 'becha', 'patta', 'kosin', 'दो', 'पत्ता', 'डोलो']));
      final en = await repo.vocabulary(VoiceLanguage.english, index);
      expect(en, contains('dolo'));
      expect(en.any((w) => w.contains(RegExp('[\u0900-\u097F]'))), isFalse);
      expect(hi.toSet().length, hi.length, reason: 'no duplicates');
    });

    test('facts ignore expired stock for the sellable count and price the FEFO batch', () async {
      await env.stockIn(dolo, 'EXP', testToday.subtract(const Duration(days: 10)), 20, mrpPaise: 2500);
      await env.stockIn(dolo, 'A', testToday.add(const Duration(days: 100)), 30, mrpPaise: 3000);
      await env.stockIn(dolo, 'B', testToday.add(const Duration(days: 300)), 40, mrpPaise: 3500);
      final f = (await repo.facts(dolo))!;
      expect(f.stock, 70);
      expect(f.expiredStock, 20);
      expect(f.mrpPaise, 3000);
      expect(f.mrpLabel, '₹30.00 per strip');
      expect(f.nearestExpiry, isNotNull);
    });

    test('low stock: below the alert level, or sold out after selling', () async {
      final a = await env.product('Alpha');
      final b = await env.product('Beta');
      await (env.db.update(env.db.products)..where((p) => p.id.equals(a)))
          .write(const ProductsCompanion(lowStockThreshold: Value(50)));
      await env.stockIn(a, 'A1', testToday.add(const Duration(days: 200)), 20);
      await (env.db.update(env.db.products)..where((p) => p.id.equals(b)))
          .write(const ProductsCompanion(saleCount: Value(3)));
      final rows = await repo.lowStock();
      expect(rows.map((r) => r.productId), containsAll([a, b]));
      expect(rows.map((r) => r.productId), isNot(contains(dolo)), reason: 'never sold, no alert level');
    });

    test('substitutes share the salt and prefer in-stock', () async {
      Future<int> salt(String name, String comp) async {
        final id = await env.product(name, strength: '650');
        await (env.db.update(env.db.products)..where((p) => p.id.equals(id)))
            .write(ProductsCompanion(composition: Value(comp), compositionNorm: Value(comp.toLowerCase())));
        return id;
      }

      final x = await salt('Calpol', 'Paracetamol 650mg');
      final y = await salt('Pacimol', 'Paracetamol 650mg');
      await salt('Azee', 'Azithromycin 500mg');
      await (env.db.update(env.db.products)..where((p) => p.id.equals(dolo)))
          .write(const ProductsCompanion(composition: Value('Paracetamol 650mg'), compositionNorm: Value('paracetamol 650mg')));
      await env.stockIn(y, 'Y', testToday.add(const Duration(days: 200)), 10);
      final rows = await repo.substitutes(dolo);
      expect(rows.map((r) => r.productId), [y, x]);
    });

    test('expiring list includes expired and soon-expiring batches with stock', () async {
      await env.stockIn(dolo, 'OLD', testToday.subtract(const Duration(days: 5)), 10);
      await env.stockIn(dolo, 'SOON', testToday.add(const Duration(days: 40)), 10);
      await env.stockIn(dolo, 'LATER', testToday.add(const Duration(days: 400)), 10);
      final rows = await repo.expiring();
      expect(rows.length, 2);
      expect(rows.first.detail, startsWith('EXPIRED'));
      expect(rows.last.detail, contains('SOON'));
    });
  });
}
