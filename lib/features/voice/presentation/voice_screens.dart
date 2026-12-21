import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/log/app_log.dart';
import '../../../core/ui/feedback.dart';
import '../../inventory/data/product_repository.dart';
import '../data/model_manager.dart';
import '../data/speech_engine.dart';
import '../data/wake_word.dart';
import '../data/vosk_speech_engine.dart';
import '../domain/voice_intent.dart';
import '../domain/voice_settings.dart';
import 'shop_service.dart';
import 'voice_controller.dart';
import 'voice_providers.dart';

// ============================================================ model download

class ModelDownloadState {
  const ModelDownloadState(this.language, this.progress, {this.error});
  final VoiceLanguage language;
  final DownloadProgress? progress;
  final String? error;
}

/// Lives outside the screen so a download continues if the user goes back.
class ModelDownloadNotifier extends Notifier<ModelDownloadState?> {
  Completer<void>? _cancel;

  @override
  ModelDownloadState? build() => null;

  bool get running => _cancel != null;

  Future<void> start(VoiceLanguage language) async {
    if (running) return;
    final cancel = _cancel = Completer<void>();
    state = ModelDownloadState(language, const DownloadProgress(0, 0, 'download'));
    try {
      final models = await ref.read(modelManagerProvider.future);
      await models.install(
        kVoskModels[language]!,
        cancel: cancel,
        onProgress: (p) => state = ModelDownloadState(language, p),
      );
      state = null;
      ref.invalidate(modelInstalledProvider(language));
      AppLog.info('Voice model ${language.name} installed');
    } on ModelDownloadException catch (e) {
      state = ModelDownloadState(language, null, error: e.message);
    } catch (e, st) {
      AppLog.error('Model install failed', e, st);
      state = ModelDownloadState(language, null, error: 'Download failed. Please try again.');
    } finally {
      _cancel = null;
    }
  }

  void cancel() {
    final c = _cancel;
    if (c != null && !c.isCompleted) c.complete();
  }
}

final modelDownloadProvider = NotifierProvider<ModelDownloadNotifier, ModelDownloadState?>(ModelDownloadNotifier.new);

final modelInstalledProvider = FutureProvider.family<bool, VoiceLanguage>((ref, language) async {
  final models = await ref.watch(modelManagerProvider.future);
  return await models.installedPath(kVoskModels[language]!) != null;
});

final batteryOkProvider = FutureProvider<bool>((ref) => ShopService.ignoringBatteryOptimizations);

// ============================================================ settings screen

class VoiceSettingsScreen extends ConsumerStatefulWidget {
  const VoiceSettingsScreen({super.key});

  @override
  ConsumerState<VoiceSettingsScreen> createState() => _VoiceSettingsScreenState();
}

class _VoiceSettingsScreenState extends ConsumerState<VoiceSettingsScreen> with WidgetsBindingObserver {
  int _aboutTaps = 0;
  bool _shopRunning = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refreshShop());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      ref.invalidate(batteryOkProvider);
      unawaited(_refreshShop());
    }
  }

  Future<void> _refreshShop() async {
    final r = await ShopService.isRunning;
    if (mounted) setState(() => _shopRunning = r);
  }

  VoiceSettingsNotifier get _n => ref.read(voiceSettingsProvider.notifier);

  Future<void> _toggleShop(bool on, VoiceSettings s) async {
    if (!on) {
      await ShopService.stop();
      await _n.change((x) => x.copyWith(shopMode: false));
      await _refreshShop();
      return;
    }
    final msg = await ShopService.start();
    if (!mounted) return;
    if (msg != null) {
      showError(context, msg);
      return;
    }
    await _n.change((x) => x.copyWith(shopMode: true));
    await _refreshShop();
    if (!s.batteryPromptShown && !await ShopService.ignoringBatteryOptimizations && mounted) {
      await _n.change((x) => x.copyWith(batteryPromptShown: true));
      if (mounted) await _batteryGuide();
    }
  }

  Future<void> _batteryGuide() async {
    final go = await confirm(
      context,
      'Keep voice running',
      'Some phones stop apps in the background to save battery. To keep the shop open for voice:\n\n'
          '1. Tap "Open settings".\n'
          '2. Find ChemistVoice.\n'
          '3. Choose "Don\'t optimise" or "Unrestricted".',
      ok: 'Open settings',
      cancel: 'Later',
    );
    if (go) await ShopService.openBatterySettings();
  }

  @override
  Widget build(BuildContext context) {
    final async = ref.watch(voiceSettingsProvider);
    final s = async.value;
    if (s == null) {
      return Scaffold(appBar: AppBar(title: const Text('Voice')), body: const Center(child: CircularProgressIndicator()));
    }
    final battery = ref.watch(batteryOkProvider).value;
    const head = TextStyle(fontSize: 15, fontWeight: FontWeight.w700);
    Widget section(String t) => Padding(padding: const EdgeInsets.fromLTRB(16, 20, 16, 4), child: Text(t, style: head));

    return Scaffold(
      appBar: AppBar(title: const Text('Voice')),
      body: ListView(padding: const EdgeInsets.only(bottom: 120), children: [
        section('Shop'),
        SwitchListTile(
          secondary: const Icon(Icons.storefront),
          title: const Text('Shop is open (voice in background)'),
          subtitle: const Text('Keeps a notification with a "Speak" button. Turn off when you close the shop.'),
          value: _shopRunning,
          onChanged: (v) => _toggleShop(v, s),
        ),
        SwitchListTile(
          secondary: const Icon(Icons.hearing),
          title: const Text('Wake phrase "$kWakePhraseLabel"'),
          subtitle: Text(s.engine != SpeechEngineId.vosk
              ? 'Needs the offline model (Vosk) below.'
              : 'Say it, hear a beep, then say the command – no tapping. Works only while the shop is open. '
                  'Keeps the voice model in memory and uses more battery. Off by default.'),
          value: s.wakeWord,
          onChanged: s.engine != SpeechEngineId.vosk ? null : (v) => _n.change((x) => x.copyWith(wakeWord: v)),
        ),
        if (battery == false)
          ListTile(
            leading: const Icon(Icons.battery_alert),
            title: const Text('Battery saver may stop voice'),
            subtitle: const Text('Tap to allow ChemistVoice to run in the background'),
            onTap: _batteryGuide,
          ),
        section('Speech recogniser'),
        RadioGroup<SpeechEngineId>(
          groupValue: s.engine,
          onChanged: (v) => _n.change((x) => x.copyWith(engine: v)),
          child: Column(children: [
            for (final e in SpeechEngineId.values)
              RadioListTile<SpeechEngineId>(
                value: e,
                title: Text(e.label),
                subtitle: Text(e == SpeechEngineId.vosk
                    ? 'Recommended. Works with no internet; listens for your medicine names.'
                    : 'Uses the phone\'s offline speech pack. On Android 11 and older it may use the internet when on.'),
              ),
          ]),
        ),
        section('Language'),
        RadioGroup<VoiceLanguage>(
          groupValue: s.language,
          onChanged: (v) => _n.change((x) => x.copyWith(language: v)),
          child: Column(children: [
            for (final l in VoiceLanguage.values) RadioListTile<VoiceLanguage>(value: l, title: Text(l.label)),
          ]),
        ),
        if (s.engine == SpeechEngineId.vosk) _ModelTile(language: s.language),
        section('Options'),
        SwitchListTile(
          title: const Text('Speak the result'),
          subtitle: const Text('"Dolo 650, 10 strips added"'),
          value: s.readBack,
          onChanged: (v) => _n.change((x) => x.copyWith(readBack: v)),
        ),
        SwitchListTile(
          title: const Text('Floating mic button'),
          subtitle: const Text('Drag it anywhere on the screen'),
          value: s.showBubble,
          onChanged: (v) => _n.change((x) => x.copyWith(showBubble: v)),
        ),
        SwitchListTile(
          title: const Text('Listen only for my medicines'),
          subtitle: const Text('Better accuracy in a noisy shop (offline model)'),
          value: s.restrictVocabulary,
          onChanged: (v) => _n.change((x) => x.copyWith(restrictVocabulary: v)),
        ),
        ListTile(
          leading: const Icon(Icons.record_voice_over),
          title: const Text('Teach a medicine name'),
          subtitle: const Text('If voice keeps getting a name wrong, say it 3 times'),
          onTap: () => context.push('/settings/voice/teach'),
        ),
        section('What you can say'),
        const Padding(
          padding: EdgeInsets.fromLTRB(16, 0, 16, 0),
          child: Text(
            '• "Dolo 650 das patta aaya" (add stock)\n'
            '• "Crocin do patta becha" (sell)\n'
            '• "Azithral kitna bacha hai?" (stock)\n'
            '• "Pan 40 kahan rakha hai?" (rack)\n'
            '• "Combiflam ka rate kya hai?" (price)\n'
            '• "Dolo ka substitute" (same salt)\n'
            '• "Kya kya khatam ho raha hai?" (low stock)\n'
            '• "Kaun si dawai expire ho rahi hai?" (expiring)\n'
            '• "Undo kar do" (undo last entry)',
            style: TextStyle(fontSize: 16, height: 1.5),
          ),
        ),
        ListTile(
          leading: const Icon(Icons.info_outline),
          title: const Text('About voice'),
          subtitle: const Text('Speech is processed on this phone. Audio clips are deleted after 90 days.'),
          onTap: () {
            if (++_aboutTaps >= 7) {
              _aboutTaps = 0;
              context.push('/settings/voice/debug');
            }
          },
        ),
      ]),
    );
  }
}

class _ModelTile extends ConsumerWidget {
  const _ModelTile({required this.language});
  final VoiceLanguage language;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final spec = kVoskModels[language]!;
    final installed = ref.watch(modelInstalledProvider(language)).value;
    final dl = ref.watch(modelDownloadProvider);
    final n = ref.read(modelDownloadProvider.notifier);
    final mine = dl?.language == language ? dl : null;

    if (mine?.progress != null) {
      final p = mine!.progress!;
      final label = switch (p.stage) {
        'verify' => 'Checking the file…',
        'unpack' => 'Unpacking…',
        _ => p.total > 0
            ? 'Downloading ${(p.received / 1048576).toStringAsFixed(1)} of ${(p.total / 1048576).toStringAsFixed(0)} MB'
            : 'Starting download…',
      };
      return ListTile(
        leading: const Icon(Icons.downloading),
        title: Text(label),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 8),
          child: LinearProgressIndicator(value: p.stage == 'download' && p.total > 0 ? p.fraction : null),
        ),
        trailing: TextButton(onPressed: n.cancel, child: const Text('Cancel')),
      );
    }
    if (installed == true) {
      return ListTile(
        leading: const Icon(Icons.offline_pin, color: Colors.green),
        title: Text('${language.label} model ready'),
        subtitle: const Text('Works without internet'),
        trailing: TextButton(
          onPressed: () async {
            if (!await confirm(context, 'Delete voice model?', 'You can download it again later (${spec.sizeLabel}).',
                ok: 'Delete')) {
              return;
            }
            await ref.read(voiceControllerProvider.notifier).releaseEngines();
            await (await ref.read(modelManagerProvider.future)).delete(spec);
            ref.invalidate(modelInstalledProvider(language));
          },
          child: const Text('Delete'),
        ),
      );
    }
    return ListTile(
      leading: const Icon(Icons.download),
      title: Text('Download ${language.label} model (${spec.sizeLabel})'),
      subtitle: Text(mine?.error ??
          'One time, needs internet. Use Wi-Fi if you can. After this, voice works offline.'),
      trailing: FilledButton(onPressed: () => n.start(language), child: Text(mine?.error != null ? 'Retry' : 'Download')),
    );
  }
}

// ============================================================ teach a name

class TeachNameScreen extends ConsumerStatefulWidget {
  const TeachNameScreen({super.key});

  @override
  ConsumerState<TeachNameScreen> createState() => _TeachNameScreenState();
}

class _TeachNameScreenState extends ConsumerState<TeachNameScreen> {
  static const _times = 3;
  ProductDetail? _product;
  final _heard = <String>[];
  bool _listening = false;

  Future<void> _pick() async {
    final id = await context.push<int>('/pick-product');
    if (id == null || !mounted) return;
    final d = await ref.read(productRepositoryProvider).detail(id);
    if (!mounted) return;
    setState(() {
      _product = d;
      _heard.clear();
    });
  }

  Future<void> _listen() async {
    setState(() => _listening = true);
    final text = await ref.read(voiceControllerProvider.notifier).transcribeOnly();
    if (!mounted) return;
    setState(() {
      _listening = false;
      if (text != null && text.trim().isNotEmpty) _heard.add(text.trim());
    });
  }

  /// What the matcher will look up: the parser's medicine words.
  static String aliasPhrase(String heard) {
    final cmd = const VoiceIntentParser().parse(heard);
    return cmd.productTokens.isNotEmpty ? cmd.productTokens.join(' ') : cmd.normalized;
  }

  Future<void> _save() async {
    final p = _product!;
    final phrases = {for (final h in _heard) aliasPhrase(h)}..removeWhere((s) => s.trim().isEmpty);
    final ok = await guard(context, () async {
      for (final ph in phrases) {
        await ref.read(voiceRepositoryProvider).learnAlias(ph, p.product.id, source: 'manual');
      }
      ref.invalidate(voiceAliasesProvider);
    }, success: 'Saved. Voice will now understand ${p.displayName}.');
    if (ok != null && mounted) context.pop();
  }

  @override
  Widget build(BuildContext context) {
    final p = _product;
    final done = _heard.length >= _times;
    const big = TextStyle(fontSize: 18);
    return Scaffold(
      appBar: AppBar(title: const Text('Teach a medicine name')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 16, 16, 120), children: [
        const Text('1. Choose the medicine', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: _pick,
          icon: const Icon(Icons.medication),
          label: Text(p == null ? 'Choose medicine' : p.displayName, style: big),
        ),
        const SizedBox(height: 24),
        Text('2. Say its name the way you say it ($_times times)',
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w700)),
        const SizedBox(height: 8),
        for (var k = 0; k < _heard.length; k++)
          ListTile(
            leading: CircleAvatar(child: Text('${k + 1}')),
            title: Text('"${_heard[k]}"', style: big),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              onPressed: () => setState(() => _heard.removeAt(k)),
            ),
          ),
        if (!done)
          FilledButton.icon(
            onPressed: p == null || _listening ? null : _listen,
            icon: Icon(_listening ? Icons.hearing : Icons.mic),
            label: Text(_listening ? 'Listening…' : 'Say it (${_heard.length + 1} of $_times)', style: big),
          ),
        const SizedBox(height: 24),
        FilledButton(
          onPressed: p != null && done ? _save : null,
          child: const Text('Save', style: big),
        ),
      ]),
    );
  }
}

// ============================================================ debug

class _DebugLine {
  _DebugLine(this.label, this.text, {this.confidence, this.ms});
  final String label;
  final String text;
  final double? confidence;
  final int? ms;
}

/// Hidden (tap "About voice" 7 times). Compares recognisers and shows how a
/// sentence is parsed and matched.
class VoiceDebugScreen extends ConsumerStatefulWidget {
  const VoiceDebugScreen({super.key});

  @override
  ConsumerState<VoiceDebugScreen> createState() => _VoiceDebugScreenState();
}

class _VoiceDebugScreenState extends ConsumerState<VoiceDebugScreen> {
  final _text = TextEditingController();
  final _log = <_DebugLine>[];
  String _parse = '';
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  void _add(_DebugLine l) {
    AppLog.info('[voice-debug] ${l.label}: "${l.text}" conf=${l.confidence?.toStringAsFixed(2)} ${l.ms}ms');
    if (mounted) setState(() => _log.insert(0, l));
  }

  Future<void> _explain() async {
    final t = _text.text.trim();
    if (t.isEmpty) return;
    final sw = Stopwatch()..start();
    final i = await (await ref.read(interpreterWorkerProvider.future)).interpret(t);
    final c = i.command;
    setState(() => _parse = [
          'Normalised: ${c.normalized}',
          'Intent: ${c.intent.name}${c.problem != null ? '  (problem: ${c.problem})' : ''}',
          'Qty: ${c.qty ?? '-'}  Unit: ${c.unit ?? '-'}',
          'Medicine words: ${c.productPhrase.isEmpty ? '-' : c.productPhrase}',
          for (final m in i.match.candidates)
            '  ${m.score.toStringAsFixed(3)}  ${m.entry.name} ${m.entry.strength}${m.viaAlias ? '  (alias)' : ''}',
          'Confident: ${i.match.isConfident}  gap ${i.match.gap.toStringAsFixed(3)}',
          '${sw.elapsedMilliseconds} ms (background isolate)',
        ].join('\n'));
  }

  /// Vosk listens once (restricted), then the SAME recorded audio is decoded
  /// again without the restriction, and with the other language model.
  Future<void> _compareVosk() async {
    setState(() => _busy = true);
    try {
      final settings = await ref.read(voiceSettingsProvider.future);
      final vosk = await ref.read(voiceControllerProvider.notifier).engine(SpeechEngineId.vosk) as VoskSpeechEngine;
      final vocab = await ref.read(voiceVocabularyProvider(settings.language).future);
      await for (final ev in vosk.listenOnce(language: settings.language, vocabulary: vocab)) {
        if (ev is SpeechFinal) {
          _add(_DebugLine('Vosk ${settings.language.name}, my medicines only', ev.result.text,
              confidence: ev.result.confidence, ms: ev.result.decodeMs));
        } else if (ev is SpeechError) {
          _add(_DebugLine('Vosk error', ev.message));
          return;
        }
      }
      final pcm = vosk.lastUtterance;
      if (pcm == null) return;
      for (final lang in VoiceLanguage.values) {
        final models = await ref.read(modelManagerProvider.future);
        if (await models.installedPath(kVoskModels[lang]!) == null) continue;
        final r = await vosk.decodePcm(pcm, language: lang);
        _add(_DebugLine('Same audio, Vosk ${lang.name}, any words', r.text, confidence: r.confidence, ms: r.ms));
      }
    } catch (e) {
      _add(_DebugLine('Error', '$e'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _platform() async {
    setState(() => _busy = true);
    try {
      final settings = await ref.read(voiceSettingsProvider.future);
      final e = await ref.read(voiceControllerProvider.notifier).engine(SpeechEngineId.platform);
      final st = await e.status();
      if (st is EngineUnavailable) {
        _add(_DebugLine('Phone recogniser', st.reason));
        return;
      }
      await for (final ev in e.listenOnce(language: settings.language)) {
        if (ev is SpeechFinal) {
          _add(_DebugLine('Phone recogniser (on-device)', ev.result.text,
              confidence: ev.result.confidence, ms: ev.result.decodeMs));
          for (final a in ev.result.alternatives.skip(1).take(2)) {
            _add(_DebugLine('  alternative', a));
          }
        } else if (ev is SpeechError) {
          _add(_DebugLine('Phone recogniser error', ev.message));
        }
      }
    } catch (e) {
      _add(_DebugLine('Error', '$e'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = ref.read(voiceControllerProvider.notifier).lastTiming;
    const mono = TextStyle(fontFamily: 'monospace', fontSize: 13);
    return Scaffold(
      appBar: AppBar(title: const Text('Voice debug')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 12, 16, 120), children: [
        Text('Last command: decode ${t.decodeMs} ms, understand ${t.matchMs} ms, '
            'end of speech → card ${t.answerMs} ms'),
        const Divider(height: 24),
        TextField(
          controller: _text,
          decoration: const InputDecoration(labelText: 'Type a command to test', border: OutlineInputBorder()),
          onSubmitted: (_) => _explain(),
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: _explain, child: const Text('Explain'))),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton(
              onPressed: () {
                final t = _text.text.trim();
                if (t.isNotEmpty) ref.read(voiceControllerProvider.notifier).handleTranscript(t);
              },
              child: const Text('Run'),
            ),
          ),
        ]),
        if (_parse.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_parse, style: mono)),
        const Divider(height: 32),
        const Text(
          'Compare recognisers. The offline model records the audio itself, so one recording is decoded '
          'several ways. The phone recogniser takes the microphone for itself (Android does not let two apps '
          'or engines share it), so say the same words again for it.',
        ),
        const SizedBox(height: 8),
        Row(children: [
          Expanded(
            child: FilledButton.tonal(onPressed: _busy ? null : _compareVosk, child: const Text('1. Speak (offline model)')),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: FilledButton.tonal(onPressed: _busy ? null : _platform, child: const Text('2. Say again (phone)')),
          ),
        ]),
        const SizedBox(height: 8),
        for (final l in _log)
          ListTile(
            dense: true,
            title: Text(l.text.isEmpty ? '(nothing)' : l.text, style: const TextStyle(fontSize: 16)),
            subtitle: Text('${l.label}'
                '${l.confidence != null ? ' · conf ${l.confidence!.toStringAsFixed(2)}' : ''}'
                '${l.ms != null ? ' · ${l.ms} ms' : ''}'),
          ),
      ]),
    );
  }
}
