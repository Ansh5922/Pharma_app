import 'dart:async';

/// Which recogniser turns speech into text.
enum SpeechEngineId {
  /// The phone's own recogniser (speech_to_text), forced on-device.
  platform,

  /// Vosk small model, vocabulary limited to commands + this shop's products.
  vosk,
}

extension SpeechEngineIdLabel on SpeechEngineId {
  String get label => switch (this) {
        SpeechEngineId.platform => "Phone's speech recogniser",
        SpeechEngineId.vosk => 'Offline model (Vosk)',
      };
}

/// Spoken language setting.
enum VoiceLanguage {
  /// Hindi + English mixed (default for Indian shops).
  hindi,
  english;

  /// BCP-47 for the platform recogniser and text-to-speech.
  String get tag => this == hindi ? 'hi-IN' : 'en-IN';
  String get label => this == hindi ? 'Hindi + English' : 'English';
}

/// What the recogniser heard.
class SpeechResult {
  const SpeechResult({
    required this.text,
    required this.engine,
    this.alternatives = const [],
    this.confidence,
    this.clipPath,
    this.audioMs = 0,
    this.decodeMs = 0,
  });

  final String text;
  final SpeechEngineId engine;

  /// Other readings, best first (platform recogniser only).
  final List<String> alternatives;

  /// 0..1 if the engine reports one.
  final double? confidence;

  /// Compressed audio clip (<= 10 s) kept as evidence; Vosk engine only,
  /// because the platform recogniser owns the microphone itself.
  final String? clipPath;

  /// Length of speech, and time from end of speech to final text.
  final int audioMs;
  final int decodeMs;

  bool get isEmpty => text.trim().isEmpty;
}

sealed class SpeechEvent {
  const SpeechEvent();
}

/// Microphone is open; waiting for speech.
class SpeechListening extends SpeechEvent {
  const SpeechListening();
}

/// Input level 0..1 for the mic animation.
class SpeechLevel extends SpeechEvent {
  const SpeechLevel(this.level);
  final double level;
}

class SpeechPartial extends SpeechEvent {
  const SpeechPartial(this.text);
  final String text;
}

/// Speech ended; decoding the final text.
class SpeechProcessing extends SpeechEvent {
  const SpeechProcessing();
}

class SpeechFinal extends SpeechEvent {
  const SpeechFinal(this.result);
  final SpeechResult result;
}

enum SpeechErrorKind {
  permissionDenied,
  modelMissing,

  /// The phone's recogniser cannot work offline for this language.
  offlineUnavailable,
  noSpeech,
  busy,
  other,
}

class SpeechError extends SpeechEvent {
  const SpeechError(this.kind, this.message);
  final SpeechErrorKind kind;

  /// Plain words for the chemist.
  final String message;
}

/// Readiness, checked before showing the mic.
sealed class EngineStatus {
  const EngineStatus();
}

class EngineReady extends EngineStatus {
  const EngineReady();
}

class EngineNeedsModel extends EngineStatus {
  const EngineNeedsModel();
}

class EngineUnavailable extends EngineStatus {
  const EngineUnavailable(this.reason);
  final String reason;
}

/// A speech recogniser. One utterance per [listenOnce]; the stream ends after
/// a [SpeechFinal] or [SpeechError].
abstract class SpeechEngine {
  SpeechEngineId get id;

  Future<EngineStatus> status();

  /// [vocabulary]: words that may be said (Vosk restricts to these; the
  /// platform recogniser ignores it). [clipDir]: where to keep the audio clip.
  Stream<SpeechEvent> listenOnce({
    required VoiceLanguage language,
    List<String> vocabulary = const [],
    String? clipDir,
  });

  /// Stop listening now and decode what was heard.
  Future<void> stop();

  /// Stop and discard.
  Future<void> cancel();

  /// Free memory (model). Called after 60 s idle.
  Future<void> release();
}
