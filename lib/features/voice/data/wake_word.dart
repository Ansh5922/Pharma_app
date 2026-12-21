import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:record/record.dart';
import 'package:voice_native/voice_native.dart';

import '../../../core/log/app_log.dart';
import '../domain/audio.dart';
import 'model_manager.dart';
import 'speech_engine.dart';

/// The wake phrase, as the recogniser may write it for each model.
const kWakePhraseLabel = 'Hello Chemist';
const kWakePhrases = <VoiceLanguage, List<String>>{
  VoiceLanguage.english: ['hello chemist'],
  VoiceLanguage.hindi: ['hello chemist', 'हेलो केमिस्ट', 'हैलो केमिस्ट'],
};

/// True if [text] (a Vosk result restricted to the wake grammar) contains
/// the wake phrase. Both words must be there, in order.
bool isWakePhrase(String text, VoiceLanguage language) {
  final t = text.toLowerCase().replaceAll('[unk]', ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.isEmpty) return false;
  for (final phrase in kWakePhrases[language]!) {
    final words = phrase.split(' ');
    var at = 0;
    var ok = true;
    for (final w in words) {
      final i = t.indexOf(w, at);
      if (i < 0) {
        ok = false;
        break;
      }
      at = i + w.length;
    }
    if (ok) return true;
  }
  return false;
}

/// Feeds speech-only audio to a Vosk recognizer that knows nothing but the
/// wake phrase (grammar = phrase words + "[unk]"). Silence and background
/// noise never reach the recognizer, so the CPU cost while idle is the
/// energy detector alone. Pure Dart around [VoskNative]; tested with a fake.
class WakeDetector {
  WakeDetector(this.vosk, this.recognizerId, this.language);
  final VoskNative vosk;
  final int recognizerId;
  final VoiceLanguage language;

  Vad _vad = _newVad();
  bool _inSpeech = false;
  final _preRoll = PcmRing(kSampleRate * 3 ~/ 10);
  final _pending = <Int16List>[];

  /// A fresh detector per utterance, keeping the learned background level.
  static Vad _newVad([double? floor]) => Vad(
        initialFloorDb: floor,
        endSilence: const Duration(milliseconds: 500),
        noSpeechTimeout: const Duration(days: 365),
        maxSpeech: const Duration(seconds: 4), // the phrase is short
      );

  static String _text(String json) {
    try {
      final m = jsonDecode(json) as Map<String, dynamic>;
      return (m['text'] ?? m['partial'] ?? '') as String;
    } catch (_) {
      return '';
    }
  }

  /// Processes [frames] (30 ms each). Returns true when the phrase is heard.
  Future<bool> add(List<Int16List> frames) async {
    var ended = false;
    for (final f in frames) {
      final ev = _vad.add(f);
      if (!_inSpeech) {
        _preRoll.add(f);
        if (ev == VadEvent.speechStart) {
          _inSpeech = true;
          _pending.add(_preRoll.toPcm());
          _preRoll.clear();
        }
        continue;
      }
      _pending.add(f);
      if (ev == VadEvent.speechEnd || ev == VadEvent.maxLength) {
        ended = true;
        break; // the rest of this batch is checked after the reset below
      }
    }
    if (_pending.isNotEmpty) {
      final pcm = PcmRing(1 << 30);
      for (final p in _pending) {
        pcm.add(p);
      }
      _pending.clear();
      final r = await vosk.accept(recognizerId, pcm.toBytes());
      if (isWakePhrase(_text(r.json), language)) return _heard();
    }
    if (ended) {
      final last = await vosk.finalResult(recognizerId);
      if (isWakePhrase(_text(last), language)) return _heard();
      await vosk.reset(recognizerId);
      _vad = _newVad(_vad.noiseFloorDb);
      _inSpeech = false;
    }
    return false;
  }

  Future<bool> _heard() async {
    await vosk.reset(recognizerId);
    _vad = _newVad(_vad.noiseFloorDb);
    _inSpeech = false;
    _pending.clear();
    return true;
  }
}

/// Listens for the wake phrase while Shop mode is on.
///
/// Size/Android design (see the M5 notes): uses the Vosk runtime already in
/// the APK instead of sherpa-onnx (whose native libraries would push the APK
/// past 30 MB). Runs only inside the app process while the shop's
/// microphone foreground service is running; never at boot.
class WakeWordSpotter {
  WakeWordSpotter(this.models, {this.vosk = const VoskNative(), AudioRecorder Function()? recorder})
      : _newRecorder = recorder ?? AudioRecorder.new;

  final ModelManager models;
  final VoskNative vosk;
  final AudioRecorder Function() _newRecorder;

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _mic;
  Timer? _tick;
  int? _recognizer;
  bool _checking = false;

  bool get isRunning => _recorder != null;

  /// Starts listening. Returns null, or a message why it cannot.
  Future<String?> start(VoiceLanguage language, void Function() onWake) async {
    if (isRunning) return null;
    final spec = kVoskModels[language]!;
    final path = await models.installedPath(spec);
    if (path == null) return 'Download the ${language.label} voice model first.';
    final recorder = _newRecorder();
    if (!await recorder.hasPermission(request: false)) {
      await recorder.dispose();
      return 'Microphone permission is needed for the wake phrase.';
    }
    try {
      await vosk.loadModel(path);
      final words = {for (final p in kWakePhrases[language]!) ...p.split(' ')};
      _recognizer = await vosk.createRecognizer(sampleRate: kSampleRate, grammar: jsonEncode([...words, '[unk]']));
    } catch (e, st) {
      AppLog.error('Wake model load failed', e, st);
      await recorder.dispose();
      return 'The voice model could not be loaded.';
    }
    final Stream<Uint8List> stream;
    try {
      stream = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: kSampleRate,
        numChannels: 1,
        androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceRecognition),
      ));
    } catch (e, st) {
      AppLog.error('Wake mic start failed', e, st);
      await recorder.dispose();
      await _closeRecognizer();
      return 'The microphone is busy.';
    }
    _recorder = recorder;
    final detector = WakeDetector(vosk, _recognizer!, language);
    final splitter = FrameSplitter();
    final batch = <Int16List>[];
    _mic = stream.listen((bytes) => batch.addAll(splitter.add(bytes)), onError: (Object e) {
      AppLog.warn('Wake mic error: $e');
      unawaited(stop());
    });
    _tick = Timer.periodic(const Duration(milliseconds: 150), (_) async {
      if (_checking || batch.isEmpty) return;
      _checking = true;
      final frames = List.of(batch);
      batch.clear();
      try {
        if (await detector.add(frames)) {
          AppLog.info('Wake phrase heard');
          await stop();
          onWake();
        }
      } catch (e, st) {
        AppLog.error('Wake detection failed', e, st);
        await stop();
      } finally {
        _checking = false;
      }
    });
    AppLog.info('Wake phrase listening');
    return null;
  }

  Future<void> _closeRecognizer() async {
    final id = _recognizer;
    _recognizer = null;
    if (id == null) return;
    try {
      await vosk.closeRecognizer(id);
    } catch (_) {
      // Already gone (model unloaded).
    }
  }

  /// Stops listening and frees the microphone (the model stays loaded for
  /// the command that usually follows; the voice controller frees it later).
  Future<void> stop() async {
    _tick?.cancel();
    _tick = null;
    await _mic?.cancel();
    _mic = null;
    final r = _recorder;
    _recorder = null;
    if (r != null) {
      try {
        await r.stop();
      } catch (_) {}
      await r.dispose();
    }
    await _closeRecognizer();
  }
}
