import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:chemist_voice/features/voice/data/speech_engine.dart';
import 'package:chemist_voice/features/voice/data/wake_word.dart';
import 'package:chemist_voice/features/voice/domain/audio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:voice_native/voice_native.dart';

/// Pretends to recognise [heard] once it has received enough audio.
class FakeVosk implements VoskNative {
  FakeVosk(this.heard, {this.partial = false});
  String heard;
  final bool partial;
  int samples = 0;
  int accepts = 0;
  int resets = 0;

  @override
  Future<VoskAccept> accept(int id, Uint8List pcm) async {
    accepts++;
    samples += pcm.length ~/ 2;
    final enough = samples >= kSampleRate ~/ 2;
    return VoskAccept(
      isFinal: false,
      json: jsonEncode({'partial': partial && enough ? heard : ''}),
    );
  }

  @override
  Future<String> finalResult(int id) async => jsonEncode({'text': heard});

  @override
  Future<void> reset(int id) async {
    resets++;
    samples = 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Int16List tone(double amp) {
  final f = Int16List(kFrameSamples);
  for (var i = 0; i < f.length; i++) {
    f[i] = (amp * 32767 * math.sin(2 * math.pi * 300 * i / kSampleRate)).round();
  }
  return f;
}

List<Int16List> frames(int n, double amp) => [for (var i = 0; i < n; i++) tone(amp)];

void main() {
  test('wake phrase matching', () {
    expect(isWakePhrase('hello chemist', VoiceLanguage.english), isTrue);
    expect(isWakePhrase('[unk] hello [unk] chemist', VoiceLanguage.english), isTrue);
    expect(isWakePhrase('chemist hello', VoiceLanguage.english), isFalse, reason: 'order matters');
    expect(isWakePhrase('hello', VoiceLanguage.english), isFalse);
    expect(isWakePhrase('[unk]', VoiceLanguage.english), isFalse);
    expect(isWakePhrase('हेलो केमिस्ट', VoiceLanguage.hindi), isTrue);
    expect(isWakePhrase('हेलो केमिस्ट', VoiceLanguage.english), isFalse);
  });

  test('silence and noise never reach the recogniser', () async {
    final vosk = FakeVosk('hello chemist');
    final d = WakeDetector(vosk, 1, VoiceLanguage.english);
    for (var i = 0; i < 20; i++) {
      expect(await d.add(frames(10, 0.0005)), isFalse);
    }
    expect(vosk.accepts, 0);
  });

  test('detects the phrase at the end of an utterance', () async {
    final vosk = FakeVosk('hello chemist');
    final d = WakeDetector(vosk, 1, VoiceLanguage.english);
    expect(await d.add(frames(20, 0.0005)), isFalse); // room noise
    expect(await d.add(frames(30, 0.3)), isFalse); // ~0.9 s of speech, no partial yet
    expect(vosk.accepts, greaterThan(0));
    expect(await d.add(frames(30, 0.0005)), isTrue); // pause ends the utterance
    expect(vosk.resets, 1);
  });

  test('other speech resets the recogniser and keeps listening', () async {
    final vosk = FakeVosk('[unk]');
    final d = WakeDetector(vosk, 1, VoiceLanguage.english);
    await d.add(frames(20, 0.0005));
    await d.add(frames(30, 0.3));
    expect(await d.add(frames(30, 0.0005)), isFalse);
    expect(vosk.resets, 1);
    vosk.heard = 'hello chemist';
    await d.add(frames(30, 0.3));
    expect(await d.add(frames(30, 0.0005)), isTrue, reason: 'second utterance is the phrase');
  });

  test('a partial result triggers without waiting for the pause', () async {
    final vosk = FakeVosk('hello chemist', partial: true);
    final d = WakeDetector(vosk, 1, VoiceLanguage.english);
    await d.add(frames(20, 0.0005));
    var heard = false;
    for (var i = 0; i < 5 && !heard; i++) {
      heard = await d.add(frames(10, 0.3));
    }
    expect(heard, isTrue);
  });
}
