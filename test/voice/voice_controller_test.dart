// End-to-end voice flow below the microphone: transcript -> parser ->
// matcher (background isolate) -> card -> InventoryService, on a real
// in-memory database. The recogniser and text-to-speech are faked.
import 'dart:io';

import 'package:chemist_voice/app/providers.dart';
import 'package:chemist_voice/core/db/app_database.dart';
import 'package:chemist_voice/core/db/seed.dart';
import 'package:chemist_voice/features/inventory/domain/pack_units.dart';
import 'package:chemist_voice/features/voice/data/speech_engine.dart';
import 'package:chemist_voice/features/voice/presentation/voice_controller.dart';
import 'package:chemist_voice/features/voice/presentation/voice_providers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_db.dart';

class FakeSpeaker implements Speaker {
  final said = <String>[];
  @override
  Future<void> say(String text, VoiceLanguage language) async => said.add(text);
  @override
  Future<void> stop() async {}
}

class FakeBill implements VoiceSaleTarget {
  final lines = <(int, String, int)>[];
  @override
  Future<Future<void> Function()> addToBill(int productId, PackLevel level, int qtyBase) async {
    final l = (productId, level.name, qtyBase);
    lines.add(l);
    return () async => lines.remove(l);
  }
}

void main() {
  late TestEnv env;
  late ProviderContainer c;
  late FakeSpeaker speaker;
  late int dolo, crocin500, crocin650, azee;
  late Directory dir;
  final now = DateTime.now();

  setUp(() async {
    env = await TestEnv.create(clock: DateTime.now);
    dir = await Directory.systemTemp.createTemp('voice_test');
    speaker = FakeSpeaker();
    dolo = await env.product('Dolo', strength: '650');
    crocin500 = await env.product('Crocin', strength: '500');
    crocin650 = await env.product('Crocin', strength: '650');
    azee = await env.product('Azee', strength: '500', perStrip: 3);
    await env.stockIn(dolo, 'D-OLD', now.add(const Duration(days: 60)), 30);
    await env.stockIn(dolo, 'D-NEW', now.add(const Duration(days: 400)), 100);
    await env.stockIn(crocin500, 'C5', now.add(const Duration(days: 300)), 50);
    await env.stockIn(crocin650, 'C6', now.add(const Duration(days: 300)), 50);
    c = ProviderContainer(overrides: [
      databaseProvider.overrideWithValue(env.db),
      actorProvider.overrideWith(() => ActorNotifier(env.inv.actor)),
      voicePathsProvider.overrideWith((ref) async => VoicePaths(models: dir.path, clips: dir.path)),
      speakerProvider.overrideWithValue(speaker),
    ]);
  });

  tearDown(() async {
    c.dispose();
    await env.close();
    await dir.delete(recursive: true);
  });

  VoiceController ctl() => c.read(voiceControllerProvider.notifier);
  VoiceState state() => c.read(voiceControllerProvider);
  Future<int> stock(int id) => env.inv.productStock(id);
  Future<int> movements() async => (await env.db.select(env.db.stockMovements).get()).length;

  test('confident ADD writes to the latest batch, flags it, shows the card and speaks', () async {
    final before = await movements();
    await ctl().handleTranscript('Dolo 650 das patta aaya', clipPath: '${dir.path}/clip.wav');
    final s = state();
    expect(s, isA<VoiceApplied>());
    s as VoiceApplied;
    expect(s.title, 'Added 10 strips Dolo 650');
    expect(s.productLine, 'Dolo 650 · Tablet');
    expect(s.stockLine, startsWith('Stock now: '));
    expect(s.note, contains('verify batch'));
    expect(await stock(dolo), 230);
    expect(await movements(), before + 1);

    final m = await (env.db.select(env.db.stockMovements)..orderBy([(m) => OrderingTerm.desc(m.id)])..limit(1)).getSingle();
    expect(m.source, StockSource.voice);
    final batch = await (env.db.select(env.db.batches)..where((b) => b.id.equals(m.batchId))).getSingle();
    expect(batch.batchNo, 'D-NEW', reason: 'voice never picks a batch: latest batch');
    expect(batch.needsVerification, isTrue);

    final audit = await (env.db.select(env.db.auditLog)..orderBy([(a) => OrderingTerm.desc(a.id)])..limit(1)).getSingle();
    expect(audit.transcript, 'Dolo 650 das patta aaya');
    expect(audit.confidence, greaterThanOrEqualTo(0.85));
    expect(audit.evidencePath, endsWith('clip.wav'));
    expect(speaker.said.single, contains('10 strips Dolo 650 added'));
  });

  test('Undo on the card reverses the voice entry', () async {
    await ctl().handleTranscript('Dolo 650 das patta aaya');
    expect(await stock(dolo), 230);
    await (state() as VoiceApplied).undo();
    expect(await stock(dolo), 130);
    expect(state(), isA<VoiceMessage>());
  });

  test('confident SELL uses FEFO (earliest expiry first)', () async {
    await ctl().handleTranscript('dolo 650 do patta becha');
    expect(state(), isA<VoiceApplied>());
    expect((state() as VoiceApplied).title, 'Sold 2 strips Dolo 650');
    final old = await (env.db.select(env.db.batches)..where((b) => b.batchNo.equals('D-OLD'))).getSingle();
    expect(await env.inv.batchStock(old.id), 10);
  });

  test('Hindi script from the recogniser works the same', () async {
    await ctl().handleTranscript('डोलो 650 दो पत्ता बेचा');
    expect(state(), isA<VoiceApplied>());
    expect(await stock(dolo), 110);
  });

  test('ambiguous name: top choices, nothing written until a tap', () async {
    final before = await movements();
    await ctl().handleTranscript('crocin ek patta becha');
    final s = state();
    expect(s, isA<VoiceChoose>());
    s as VoiceChoose;
    expect(s.options.map((o) => o.productId), containsAll([crocin500, crocin650]));
    expect(await movements(), before, reason: 'nothing is written without confirmation');

    await ctl().choose(crocin650);
    expect(state(), isA<VoiceApplied>());
    expect(await stock(crocin650), 40);
    expect(await stock(crocin500), 50);
    // "crocin" is part of the name: choosing a variant is not a mishearing.
    expect(await env.db.select(env.db.voiceAliases).get(), isEmpty);
  });

  test('a corrected mishearing is learned and used next time', () async {
    await ctl().handleTranscript('ajithral do patta aaya');
    var s = state();
    expect(s, isA<VoiceChoose>(), reason: 'unknown word, not confident');
    await ctl().choose(azee);
    expect(await stock(azee), 6);
    final aliases = await env.db.select(env.db.voiceAliases).get();
    expect(aliases.single.phrase, 'ajithral');
    expect(aliases.single.productId, azee);

    await ctl().handleTranscript('ajithral do patta aaya');
    s = state();
    expect(s, isA<VoiceApplied>(), reason: 'aliases are checked first');
    expect(await stock(azee), 12);
  });

  test('no quantity said: asks instead of guessing', () async {
    final before = await movements();
    await ctl().handleTranscript('dolo 650 aaya');
    expect(state(), isA<VoiceChoose>());
    expect(await movements(), before);
  });

  test('voice search answers without writing', () async {
    await (env.db.update(env.db.products)..where((p) => p.id.equals(dolo)))
        .write(const ProductsCompanion(rack: Value('Rack B2')));
    final before = await movements();

    await ctl().handleTranscript('dolo 650 kitna bacha hai');
    var s = state() as VoiceAnswer;
    expect(s.title, 'Dolo 650');
    expect(s.rows.first.detail, '13 strips');
    expect(speaker.said.last, startsWith('Dolo 650:'));

    await ctl().handleTranscript('dolo 650 kahan rakha hai');
    s = state() as VoiceAnswer;
    expect(s.spoken, 'Dolo 650 is in Rack B2.');

    await ctl().handleTranscript('dolo 650 ka rate kya hai');
    s = state() as VoiceAnswer;
    expect(s.rows.first.detail, contains('₹30.00'));

    await ctl().handleTranscript('kaun si dawai expire hone wali hai');
    s = state() as VoiceAnswer;
    expect(s.rows.map((r) => r.detail).join(), contains('D-OLD'));

    expect(await movements(), before);
  });

  test('UNDO by voice asks first, then undoes the last entry', () async {
    await ctl().handleTranscript('dolo 650 do patta becha');
    expect(await stock(dolo), 110);
    await ctl().handleTranscript('undo kar do');
    final s = state();
    expect(s, isA<VoiceConfirm>());
    expect(await stock(dolo), 110, reason: 'not undone until confirmed');
    await (s as VoiceConfirm).onConfirm();
    expect(await stock(dolo), 130);
  });

  test('selling more than stock is refused with a clear message', () async {
    final before = await movements();
    await ctl().handleTranscript('crocin 650 das dabba becha');
    final s = state();
    expect(s, isA<VoiceMessage>());
    expect((s as VoiceMessage).text, contains('Only 50'));
    expect(await movements(), before);
  });

  test('a unit the medicine does not have is explained, not guessed', () async {
    await ctl().handleTranscript('dolo 650 do shishi aaya');
    expect(state(), isA<VoiceMessage>());
    expect((state() as VoiceMessage).text, contains('not kept in bottles'));
  });

  test('with a bill open, SELL adds a bill line instead of a quick sale', () async {
    final bill = FakeBill();
    ctl().saleTarget = bill;
    final before = await movements();
    await ctl().handleTranscript('dolo 650 do patta');
    expect(state(), isA<VoiceApplied>());
    expect((state() as VoiceApplied).title, 'Added to bill: 2 strips Dolo 650');
    expect(bill.lines.single, (dolo, 'strip', 20));
    expect(await movements(), before);
    await (state() as VoiceApplied).undo();
    expect(bill.lines, isEmpty);
  });

  test('read-back can be turned off', () async {
    await c.read(voiceSettingsProvider.notifier).change((s) => s.copyWith(readBack: false));
    await ctl().handleTranscript('dolo 650 kitna hai');
    expect(state(), isA<VoiceAnswer>());
    expect(speaker.said, isEmpty);
  });

  test('gibberish is not acted on', () async {
    final before = await movements();
    await ctl().handleTranscript('haan ji namaste');
    expect(state(), isA<VoiceMessage>());
    expect(await movements(), before);
  });

  test('answer is ready well within 1.5 s on the full seed catalogue', () async {
    await Seeder(env.db).seedProducts(File('assets/seed/medicines.json').readAsStringSync());
    c.invalidate(productIndexProvider);
    await c.read(interpreterWorkerProvider.future); // warm-up, done once per session
    final sw = Stopwatch()..start();
    await ctl().handleTranscript('dolo 650 kitna hai');
    sw.stop();
    // The seed also has a Dolo 650, so this may ask which one; either way a card is up.
    expect(state(), anyOf(isA<VoiceAnswer>(), isA<VoiceChoose>()));
    // ignore: avoid_print
    print('transcript -> answer card: ${sw.elapsedMilliseconds} ms (host)');
    expect(sw.elapsedMilliseconds, lessThan(1500));
  });
}
