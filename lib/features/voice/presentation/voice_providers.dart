import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:voice_native/voice_native.dart';

import '../../../app/providers.dart';
import '../../../core/log/app_log.dart';
import '../data/model_manager.dart';
import '../data/platform_speech_engine.dart';
import '../data/speech_engine.dart';
import '../data/voice_actions.dart';
import '../data/voice_repository.dart';
import '../data/vosk_speech_engine.dart';
import '../domain/voice_settings.dart';

/// Where speech models and audio clips live (app-private storage).
class VoicePaths {
  const VoicePaths({required this.models, required this.clips});
  final String models;
  final String clips;
}

final voicePathsProvider = FutureProvider<VoicePaths>((ref) async {
  final root = await getApplicationSupportDirectory();
  return VoicePaths(models: p.join(root.path, 'speech_models'), clips: p.join(root.path, 'voice_clips'));
});

final modelManagerProvider = FutureProvider<ModelManager>(
  (ref) async => ModelManager((await ref.watch(voicePathsProvider.future)).models),
);

final voiceRepositoryProvider = Provider<VoiceRepository>(
  (ref) => VoiceRepository(ref.watch(databaseProvider), ref.watch(productRepositoryProvider), ref.watch(actorProvider)),
);

final voiceActionsProvider = Provider<VoiceActions>((ref) => VoiceActions(ref.watch(inventoryServiceProvider)));

class VoiceSettingsNotifier extends AsyncNotifier<VoiceSettings> {
  @override
  Future<VoiceSettings> build() => ref.watch(voiceRepositoryProvider).settings();

  Future<VoiceSettings> change(VoiceSettings Function(VoiceSettings) edit) async {
    final next = edit(state.value ?? await future);
    state = AsyncData(next);
    await ref.read(voiceRepositoryProvider).saveSettings(next);
    return next;
  }
}

final voiceSettingsProvider = AsyncNotifierProvider<VoiceSettingsNotifier, VoiceSettings>(VoiceSettingsNotifier.new);

/// Learned "heard phrase -> product" pairs. Invalidate after teaching.
final voiceAliasesProvider = FutureProvider<Map<String, int>>((ref) => ref.watch(voiceRepositoryProvider).aliases());

/// Background isolate with the matcher for this shop's products + aliases.
final interpreterWorkerProvider = FutureProvider<InterpreterWorker>((ref) async {
  final index = await ref.watch(productIndexProvider.future);
  final aliases = await ref.watch(voiceAliasesProvider.future);
  final w = await InterpreterWorker.spawn(index.entries, aliases);
  ref.onDispose(w.dispose);
  return w;
});

/// Words the restricted recogniser listens for, per language.
final voiceVocabularyProvider = FutureProvider.family<List<String>, VoiceLanguage>((ref, language) async {
  final index = await ref.watch(productIndexProvider.future);
  ref.watch(voiceAliasesProvider);
  return ref.watch(voiceRepositoryProvider).vocabulary(language, index);
});

typedef SpeechEngineFactory = SpeechEngine Function(SpeechEngineId id, ModelManager models);

final speechEngineFactoryProvider = Provider<SpeechEngineFactory>(
  (ref) => (id, models) => switch (id) {
        SpeechEngineId.platform => PlatformSpeechEngine(),
        SpeechEngineId.vosk => VoskSpeechEngine(models),
      },
);

/// Spoken read-back. Overridden in tests.
abstract class Speaker {
  Future<void> say(String text, VoiceLanguage language);
  Future<void> stop();
}

class AndroidSpeaker implements Speaker {
  const AndroidSpeaker([this._tts = const TtsNative()]);
  final TtsNative _tts;

  @override
  Future<void> say(String text, VoiceLanguage language) async {
    try {
      // Replies are short English phrases with medicine names; an Indian
      // English voice reads those best, Hindi voice as the fallback.
      final ok = await _tts.speak(text, locales: const ['en-IN', 'hi-IN', 'en-US', 'en']);
      if (!ok) AppLog.warn('No text-to-speech voice installed');
    } catch (e) {
      AppLog.warn('Speak failed: $e');
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _tts.stop();
    } catch (_) {}
  }
}

final speakerProvider = Provider<Speaker>((ref) => const AndroidSpeaker());

/// Clips folder; purges audio older than 90 days (transcripts stay).
Future<void> purgeVoiceClips(VoicePaths paths) => purgeOldClips(Directory(paths.clips));
