import 'package:flutter/services.dart';

/// Result of feeding audio to a recognizer.
class VoskAccept {
  const VoskAccept({required this.isFinal, required this.json});

  /// True when Vosk detected the end of an utterance; [json] is then a full
  /// result (`{"text": ...}`), otherwise a partial (`{"partial": ...}`).
  final bool isFinal;
  final String json;
}

/// Official Vosk Android library. Every call runs on a background thread in
/// the plugin; the model is shared by all Flutter engines in the process.
class VoskNative {
  const VoskNative();

  static const _ch = MethodChannel('chemistvoice/vosk');

  /// Loads the unpacked model directory (no-op if already loaded).
  Future<void> loadModel(String path) => _ch.invokeMethod<bool>('loadModel', {'path': path});

  /// Frees the model and every recognizer (native memory).
  Future<void> unloadModel() => _ch.invokeMethod<bool>('unloadModel');

  Future<String?> loadedModel() => _ch.invokeMethod<String>('loadedModel');

  /// [grammar] is a JSON list of allowed words/phrases (may include "[unk]"),
  /// or null for the model's full vocabulary.
  Future<int> createRecognizer({int sampleRate = 16000, String? grammar}) async =>
      (await _ch.invokeMethod<int>('createRecognizer', {'sampleRate': sampleRate, 'grammar': grammar}))!;

  /// Feeds 16-bit little-endian mono PCM.
  Future<VoskAccept> accept(int id, Uint8List pcm) async {
    final r = (await _ch.invokeMapMethod<String, Object?>('accept', {'id': id, 'bytes': pcm}))!;
    return VoskAccept(isFinal: r['final'] == true, json: (r['json'] as String?) ?? '{}');
  }

  Future<String> finalResult(int id) async => (await _ch.invokeMethod<String>('finalResult', {'id': id})) ?? '{}';

  Future<void> reset(int id) => _ch.invokeMethod<bool>('reset', {'id': id});

  Future<void> closeRecognizer(int id) => _ch.invokeMethod<bool>('closeRecognizer', {'id': id});
}

/// Android TextToSpeech with the phone's installed voices.
class TtsNative {
  const TtsNative();

  static const _ch = MethodChannel('chemistvoice/tts');

  /// Speaks [text] in the first available of [locales] ("hi-IN", "en-IN").
  /// Completes when speaking ends; false if no voice was available.
  Future<bool> speak(String text, {List<String> locales = const ['en-IN']}) async =>
      (await _ch.invokeMethod<bool>('speak', {'text': text, 'locales': locales})) ?? false;

  /// The first locale of [locales] with an installed voice, or null.
  Future<String?> available(List<String> locales) => _ch.invokeMethod<String>('available', {'locales': locales});

  Future<void> stop() => _ch.invokeMethod<bool>('stop');
}

class DeviceNative {
  const DeviceNative();

  static const _ch = MethodChannel('chemistvoice/device');

  /// Plays a short beep; false if the phone could not.
  Future<bool> beep() async => (await _ch.invokeMethod<bool>('beep')) ?? false;

  /// Bytes free on the volume holding [path].
  Future<int> freeBytes(String path) async => (await _ch.invokeMethod<int>('freeBytes', {'path': path})) ?? 0;
}
