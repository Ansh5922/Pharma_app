import '../data/speech_engine.dart';

/// Voice preferences (stored as JSON in the settings table).
class VoiceSettings {
  const VoiceSettings({
    this.engine = SpeechEngineId.vosk,
    this.language = VoiceLanguage.hindi,
    this.readBack = true,
    this.showBubble = true,
    this.restrictVocabulary = true,
    this.shopMode = false,
    this.batteryPromptShown = false,
    this.wakeWord = false,
  });

  final SpeechEngineId engine;
  final VoiceLanguage language;

  /// Speak the result ("Dolo 650, 10 strips added").
  final bool readBack;

  /// Floating mic bubble over every screen.
  final bool showBubble;

  /// Vosk: only listen for command words + this shop's product names.
  final bool restrictVocabulary;

  /// The user started the shop (foreground service). Stays true until they
  /// stop it, so a killed service can be offered back ("Voice paused").
  final bool shopMode;
  final bool batteryPromptShown;

  /// Listen for "Hello Chemist" while the shop is open (off by default).
  final bool wakeWord;

  VoiceSettings copyWith({
    SpeechEngineId? engine,
    VoiceLanguage? language,
    bool? readBack,
    bool? showBubble,
    bool? restrictVocabulary,
    bool? shopMode,
    bool? batteryPromptShown,
    bool? wakeWord,
  }) =>
      VoiceSettings(
        engine: engine ?? this.engine,
        language: language ?? this.language,
        readBack: readBack ?? this.readBack,
        showBubble: showBubble ?? this.showBubble,
        restrictVocabulary: restrictVocabulary ?? this.restrictVocabulary,
        shopMode: shopMode ?? this.shopMode,
        batteryPromptShown: batteryPromptShown ?? this.batteryPromptShown,
        wakeWord: wakeWord ?? this.wakeWord,
      );

  Map<String, Object?> toJson() => {
        'engine': engine.name,
        'language': language.name,
        'readBack': readBack,
        'showBubble': showBubble,
        'restrictVocabulary': restrictVocabulary,
        'shopMode': shopMode,
        'batteryPromptShown': batteryPromptShown,
        'wakeWord': wakeWord,
      };

  factory VoiceSettings.fromJson(Map<String, Object?> j) {
    T pick<T extends Enum>(List<T> values, Object? name, T fallback) =>
        values.where((v) => v.name == name).firstOrNull ?? fallback;
    return VoiceSettings(
      engine: pick(SpeechEngineId.values, j['engine'], SpeechEngineId.vosk),
      language: pick(VoiceLanguage.values, j['language'], VoiceLanguage.hindi),
      readBack: j['readBack'] as bool? ?? true,
      showBubble: j['showBubble'] as bool? ?? true,
      restrictVocabulary: j['restrictVocabulary'] as bool? ?? true,
      shopMode: j['shopMode'] as bool? ?? false,
      batteryPromptShown: j['batteryPromptShown'] as bool? ?? false,
      wakeWord: j['wakeWord'] as bool? ?? false,
    );
  }
}
