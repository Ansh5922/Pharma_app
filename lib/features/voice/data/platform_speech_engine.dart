import 'dart:async';

import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

import '../../../core/log/app_log.dart';
import 'speech_engine.dart';

/// The phone's recogniser, forced on-device (`onDevice: true`).
///
/// Android 12+ uses SpeechRecognizer.createOnDeviceSpeechRecognizer, which
/// never sends audio off the phone. On Android 7-11 the plugin can only ask
/// for offline (EXTRA_PREFER_OFFLINE); in airplane mode that is the same
/// thing, but with internet on, Google may use its server. The voice setup
/// screen says so.
class PlatformSpeechEngine implements SpeechEngine {
  PlatformSpeechEngine({SpeechToText? stt}) : _stt = stt ?? SpeechToText();

  final SpeechToText _stt;
  StreamController<SpeechEvent>? _out;
  bool _initialized = false;
  DateTime? _speechEndedAt;
  DateTime? _startedAt;

  @override
  SpeechEngineId get id => SpeechEngineId.platform;

  Future<bool> _init() async {
    if (_initialized) return true;
    _initialized = await _stt.initialize(
      onError: _onError,
      onStatus: _onStatus,
      finalTimeout: const Duration(milliseconds: 1500),
    );
    return _initialized;
  }

  @override
  Future<EngineStatus> status() async {
    try {
      if (!await _init()) {
        return const EngineUnavailable('This phone has no speech recogniser, or the microphone is blocked.');
      }
      return const EngineReady();
    } catch (e, st) {
      AppLog.error('Platform speech init failed', e, st);
      return const EngineUnavailable('The phone speech recogniser could not start.');
    }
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
    _speechEndedAt = null;
    _startedAt = DateTime.now();
    () async {
      try {
        if (!await _init()) {
          _emitError(const SpeechError(SpeechErrorKind.permissionDenied,
              'Microphone permission is needed for voice. Allow it in Settings.'));
          return;
        }
        out.add(const SpeechListening());
        await _stt.listen(
          onResult: _onResult,
          onSoundLevelChange: (db) {
            // Android reports roughly -2..10 dB.
            if (!out.isClosed) out.add(SpeechLevel(((db + 2) / 12).clamp(0.0, 1.0)));
          },
          listenOptions: SpeechListenOptions(
            onDevice: true,
            partialResults: true,
            cancelOnError: true,
            listenMode: ListenMode.confirmation,
            localeId: language.tag.replaceAll('-', '_'),
            listenFor: const Duration(seconds: 10),
            pauseFor: const Duration(seconds: 2),
          ),
        );
      } catch (e, st) {
        AppLog.error('Platform speech listen failed', e, st);
        _emitError(const SpeechError(SpeechErrorKind.other, 'Voice could not start. Please try again.'));
      }
    }();
    return out.stream;
  }

  void _onResult(SpeechRecognitionResult r) {
    final out = _out;
    if (out == null || out.isClosed) return;
    if (!r.finalResult) {
      out.add(SpeechPartial(r.recognizedWords));
      return;
    }
    final ended = _speechEndedAt ?? DateTime.now();
    out.add(SpeechFinal(SpeechResult(
      text: r.recognizedWords,
      engine: SpeechEngineId.platform,
      alternatives: [for (final a in r.alternates.skip(1)) a.recognizedWords],
      confidence: r.hasConfidenceRating ? r.confidence : null,
      audioMs: _startedAt == null ? 0 : ended.difference(_startedAt!).inMilliseconds,
      decodeMs: DateTime.now().difference(ended).inMilliseconds,
    )));
    out.close();
  }

  void _onStatus(String status) {
    final out = _out;
    if (out == null || out.isClosed) return;
    if (status == SpeechToText.notListeningStatus) {
      _speechEndedAt ??= DateTime.now();
      out.add(const SpeechProcessing());
    }
    if (status == SpeechToText.doneStatus && !_stt.hasRecognized) {
      _emitError(const SpeechError(SpeechErrorKind.noSpeech, 'I did not hear anything. Tap the mic and speak.'));
    }
  }

  void _onError(SpeechRecognitionError e) {
    AppLog.warn('Platform speech error: ${e.errorMsg} (permanent: ${e.permanent})');
    _emitError(switch (e.errorMsg) {
      'error_no_match' || 'error_speech_timeout' =>
        const SpeechError(SpeechErrorKind.noSpeech, 'I did not catch that. Please say it again.'),
      'error_permission' =>
        const SpeechError(SpeechErrorKind.permissionDenied, 'Microphone permission is needed for voice.'),
      'error_language_not_supported' || 'error_language_unavailable' || 'error_network' ||
      'error_network_timeout' || 'error_server' || 'error_server_disconnected' =>
        const SpeechError(SpeechErrorKind.offlineUnavailable,
            "The phone's recogniser has no offline pack for this language. Download it in "
            'Google app > Settings > Voice > Offline speech, or use the offline model in Voice settings.'),
      'error_busy' => const SpeechError(SpeechErrorKind.busy, 'The microphone is busy. Try again in a moment.'),
      _ => const SpeechError(SpeechErrorKind.other, 'Voice stopped unexpectedly. Please try again.'),
    });
  }

  void _emitError(SpeechError e) {
    final out = _out;
    if (out == null || out.isClosed) return;
    out.add(e);
    out.close();
  }

  @override
  Future<void> stop() async {
    _speechEndedAt ??= DateTime.now();
    if (_stt.isListening) await _stt.stop();
  }

  @override
  Future<void> cancel() async {
    if (_stt.isListening) await _stt.cancel();
    await _out?.close();
  }

  @override
  Future<void> release() async {
    // Nothing to free: the recogniser belongs to the system.
  }
}
