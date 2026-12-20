import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'package:voice_native/voice_native.dart';

import '../../../core/log/app_log.dart';
import '../domain/audio.dart';
import 'model_manager.dart';
import 'speech_engine.dart';

/// Vosk small model on the phone. We own the microphone (record package), so
/// we also get voice activity detection and keep a <= 10 s audio clip.
class VoskSpeechEngine implements SpeechEngine {
  VoskSpeechEngine(this.models, {this.vosk = const VoskNative(), AudioRecorder Function()? recorder})
      : _newRecorder = recorder ?? AudioRecorder.new;

  final ModelManager models;
  final VoskNative vosk;
  final AudioRecorder Function() _newRecorder;

  AudioRecorder? _recorder;
  StreamSubscription<Uint8List>? _mic;
  StreamController<SpeechEvent>? _out;
  Completer<void>? _stopRequested;

  // Recognizer reused across utterances while the model and vocabulary stay the same.
  int? _recognizerId;
  String? _recognizerKey;

  /// Raw 16 kHz PCM of the last utterance (debug compare screen only).
  Int16List? lastUtterance;

  @override
  SpeechEngineId get id => SpeechEngineId.vosk;

  @override
  Future<EngineStatus> status() async {
    for (final m in kVoskModels.values) {
      if (await models.installedPath(m) != null) return const EngineReady();
    }
    return const EngineNeedsModel();
  }

  @override
  Stream<SpeechEvent> listenOnce({
    required VoiceLanguage language,
    List<String> vocabulary = const [],
    String? clipDir,
  }) {
    _out?.close();
    final out = StreamController<SpeechEvent>();
    _out = out;
    _stopRequested = Completer<void>();
    unawaited(_run(out, language, vocabulary, clipDir).catchError((Object e, StackTrace st) {
      AppLog.error('Vosk listen failed', e, st);
      _emit(out, const SpeechError(SpeechErrorKind.other, 'Voice stopped unexpectedly. Please try again.'));
    }));
    return out.stream;
  }

  void _emit(StreamController<SpeechEvent> out, SpeechEvent e) {
    if (out.isClosed) return;
    out.add(e);
    if (e is SpeechFinal || e is SpeechError) out.close();
  }

  Future<void> _run(StreamController<SpeechEvent> out, VoiceLanguage language, List<String> vocabulary, String? clipDir) async {
    final spec = kVoskModels[language]!;
    final modelPath = await models.installedPath(spec);
    if (modelPath == null) {
      _emit(out, SpeechError(SpeechErrorKind.modelMissing,
          'Download the ${language.label} voice model (${spec.sizeLabel}) in Voice settings first.'));
      return;
    }

    final recorder = _newRecorder();
    _recorder = recorder;
    if (!await recorder.hasPermission(request: false)) {
      await recorder.dispose();
      _emit(out, const SpeechError(SpeechErrorKind.permissionDenied, 'Microphone permission is needed for voice.'));
      return;
    }

    // Start the mic first; audio is buffered while the model loads.
    final Stream<Uint8List> stream;
    try {
      stream = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits,
        sampleRate: kSampleRate,
        numChannels: 1,
        androidConfig: AndroidRecordConfig(audioSource: AndroidAudioSource.voiceRecognition),
      ));
    } catch (e, st) {
      AppLog.error('Mic start failed', e, st);
      await recorder.dispose();
      _emit(out, const SpeechError(SpeechErrorKind.busy, 'The microphone is busy or blocked. Try again.'));
      return;
    }
    _emit(out, const SpeechListening());

    final vad = Vad();
    final splitter = FrameSplitter();
    final preRoll = PcmRing(kSampleRate * 3 ~/ 10); // 300 ms before speech starts
    final clip = PcmRing(kSampleRate * 10); // evidence, capped at 10 s
    final toDecode = <Int16List>[];
    final ended = Completer<VadEvent?>();
    var started = false;

    _mic = stream.listen(
      (bytes) {
        for (final frame in splitter.add(bytes)) {
          final db = Vad.frameDb(frame);
          _emit(out, SpeechLevel(((db + 60) / 50).clamp(0.0, 1.0)));
          if (!started) preRoll.add(frame);
          final ev = vad.add(frame);
          if (ev == VadEvent.speechStart) {
            started = true;
            final pre = preRoll.toPcm();
            clip.add(pre);
            toDecode.add(pre);
            preRoll.clear();
            continue;
          }
          if (started) {
            clip.add(frame);
            toDecode.add(frame);
          }
          if (ev != null && !ended.isCompleted) ended.complete(ev);
        }
      },
      onError: (Object e) {
        if (!ended.isCompleted) ended.completeError(e);
      },
    );
    unawaited(_stopRequested!.future.then((_) {
      if (!ended.isCompleted) ended.complete(null);
    }));

    // Load model + recognizer while the user starts speaking.
    final grammar = vocabulary.isEmpty ? null : jsonEncode({...vocabulary, '[unk]'}.toList());
    final key = '$modelPath|${grammar?.hashCode}';
    int recId;
    try {
      await vosk.loadModel(modelPath);
      if (_recognizerId != null && _recognizerKey == key) {
        recId = _recognizerId!;
        await vosk.reset(recId);
      } else {
        if (_recognizerId != null) await vosk.closeRecognizer(_recognizerId!);
        recId = await vosk.createRecognizer(sampleRate: kSampleRate, grammar: grammar);
        _recognizerId = recId;
        _recognizerKey = key;
      }
    } catch (e, st) {
      AppLog.error('Vosk model load failed', e, st);
      await _stopMic();
      _emit(out, const SpeechError(SpeechErrorKind.modelMissing,
          'The voice model could not be loaded. Delete and download it again in Voice settings.'));
      return;
    }

    // Decode in ~120 ms batches while listening, so the final result is quick.
    var lastPartial = '';
    final segments = <String>[];
    Future<void> pump() async {
      if (toDecode.isEmpty) return;
      final pcm = PcmRing(1 << 30);
      for (final f in toDecode) {
        pcm.add(f);
      }
      toDecode.clear();
      final r = await vosk.accept(recId, pcm.toBytes());
      if (r.isFinal) segments.add(r.json); // Vosk ended a segment at a pause
      final text = [
        for (final j in segments) _textOf(j, partial: false),
        if (!r.isFinal) _textOf(r.json, partial: true),
      ].where((t) => t.isNotEmpty).join(' ');
      if (text.isNotEmpty && text != lastPartial) {
        lastPartial = text;
        _emit(out, SpeechPartial(text));
      }
    }

    VadEvent? reason;
    try {
      while (!ended.isCompleted) {
        await pump();
        await Future.any([ended.future, Future<void>.delayed(const Duration(milliseconds: 120))]);
      }
      reason = await ended.future;
    } catch (e, st) {
      AppLog.error('Mic stream failed', e, st);
    }
    final speechEnd = DateTime.now();
    await _stopMic();

    if (!started) {
      _emit(out, const SpeechError(SpeechErrorKind.noSpeech, 'I did not hear anything. Tap the mic and speak.'));
      return;
    }
    _emit(out, const SpeechProcessing());
    await pump();
    segments.add(await vosk.finalResult(recId));
    final text = segments.map((j) => _textOf(j, partial: false)).where((t) => t.isNotEmpty).join(' ');
    final text2 = text.isNotEmpty ? text : lastPartial;
    final conf = _confidence(segments);
    lastUtterance = clip.toPcm();

    String? clipPath;
    if (clipDir != null && clip.length > 0) {
      try {
        await Directory(clipDir).create(recursive: true);
        clipPath = p.join(clipDir, 'voice_${DateTime.now().millisecondsSinceEpoch}.wav');
        await File(clipPath).writeAsBytes(encodeMulawWav(clip.toPcm()), flush: true);
      } catch (e) {
        AppLog.warn('Could not save voice clip: $e');
        clipPath = null;
      }
    }
    AppLog.info('Vosk heard "$text2" (${reason?.name ?? 'stopped'}, conf ${conf?.toStringAsFixed(2)})');
    _emit(out, SpeechFinal(SpeechResult(
      text: text2,
      engine: SpeechEngineId.vosk,
      confidence: conf,
      clipPath: clipPath,
      audioMs: vad.speechLength.inMilliseconds,
      decodeMs: DateTime.now().difference(speechEnd).inMilliseconds,
    )));
  }

  static String _textOf(String json, {required bool partial}) {
    try {
      final m = jsonDecode(json) as Map<String, Object?>;
      final t = (partial ? m['partial'] : m['text']) as String? ?? '';
      return t.replaceAll('[unk]', '').replaceAll(RegExp(r'\s+'), ' ').trim();
    } catch (_) {
      return '';
    }
  }

  /// Mean word confidence (Vosk "result": [{"word", "conf"}]), ignoring [unk].
  static double? _confidence(List<String> segments) {
    try {
      final confs = <double>[];
      for (final json in segments) {
        final m = jsonDecode(json) as Map<String, Object?>;
        final words = (m['result'] as List?)?.cast<Map<String, Object?>>() ?? const [];
        for (final w in words) {
          if (w['word'] != '[unk]' && w['conf'] is num) confs.add((w['conf'] as num).toDouble());
        }
      }
      if (confs.isEmpty) return null;
      return confs.reduce((a, b) => a + b) / confs.length;
    } catch (_) {
      return null;
    }
  }

  /// Decodes recorded 16 kHz PCM with a fresh recognizer (debug compare:
  /// the same audio with and without the vocabulary restriction).
  Future<({String text, double? confidence, int ms})> decodePcm(
    Int16List pcm, {
    required VoiceLanguage language,
    List<String> vocabulary = const [],
  }) async {
    final modelPath = await models.installedPath(kVoskModels[language]!);
    if (modelPath == null) throw StateError('Voice model not downloaded');
    final sw = Stopwatch()..start();
    await vosk.loadModel(modelPath);
    final grammar = vocabulary.isEmpty ? null : jsonEncode({...vocabulary, '[unk]'}.toList());
    final id = await vosk.createRecognizer(sampleRate: kSampleRate, grammar: grammar);
    try {
      final bytes = pcm.buffer.asUint8List(pcm.offsetInBytes, pcm.lengthInBytes);
      const chunk = 8000; // 250 ms
      final segments = <String>[];
      for (var i = 0; i < bytes.length; i += chunk) {
        final r = await vosk.accept(id, Uint8List.sublistView(bytes, i, i + chunk > bytes.length ? bytes.length : i + chunk));
        if (r.isFinal) segments.add(r.json);
      }
      segments.add(await vosk.finalResult(id));
      final text = segments.map((j) => _textOf(j, partial: false)).where((t) => t.isNotEmpty).join(' ');
      return (text: text, confidence: _confidence(segments), ms: sw.elapsedMilliseconds);
    } finally {
      await vosk.closeRecognizer(id);
    }
  }

  Future<void> _stopMic() async {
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
  }

  @override
  Future<void> stop() async {
    final s = _stopRequested;
    if (s != null && !s.isCompleted) s.complete();
  }

  @override
  Future<void> cancel() async {
    await stop();
    await _stopMic();
    await _out?.close();
  }

  @override
  Future<void> release() async {
    await cancel();
    _recognizerId = null;
    _recognizerKey = null;
    try {
      await vosk.unloadModel();
    } catch (e) {
      AppLog.warn('Vosk unload failed: $e');
    }
  }
}
