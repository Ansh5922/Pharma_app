import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:voice_native/voice_native.dart';

import '../../../app/router.dart';
import '../../../core/log/app_log.dart';
import '../data/speech_engine.dart';
import '../data/wake_word.dart';
import 'shop_service.dart';
import 'voice_controller.dart';
import 'voice_providers.dart';

/// Wraps every screen (MaterialApp.router builder): the draggable mic
/// bubble, the voice result card and the "Voice paused" banner.
/// There is no Navigator above this widget: navigation goes through the router.
class VoiceOverlayHost extends ConsumerStatefulWidget {
  const VoiceOverlayHost({super.key, required this.child, this.enableService = true});
  final Widget child;

  /// Off in widget tests (no platform service).
  final bool enableService;

  @override
  ConsumerState<VoiceOverlayHost> createState() => _VoiceOverlayHostState();
}

class _VoiceOverlayHostState extends ConsumerState<VoiceOverlayHost> with WidgetsBindingObserver {
  ShopServiceBridge? _bridge;
  bool _paused = false;
  Offset? _bubble;
  WakeWordSpotter? _spotter;
  bool _syncing = false;
  bool _resync = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    if (widget.enableService) {
      try {
        ShopService.init();
        _bridge = ShopServiceBridge(ProviderScope.containerOf(context, listen: false))..attach();
      } catch (e, st) {
        AppLog.error('Shop service init failed', e, st);
      }
      unawaited(_checkPaused());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bridge?.detach();
    unawaited(_spotter?.stop());
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && widget.enableService) {
      unawaited(_checkPaused());
      unawaited(_syncWake());
    }
  }

  /// Wake phrase: listens only while it is switched on, the shop service
  /// (microphone FGS) is running and no command is being taken.
  Future<void> _syncWake() async {
    if (!widget.enableService) return;
    if (_syncing) {
      _resync = true;
      return;
    }
    _syncing = true;
    try {
      do {
        _resync = false;
        final s = await ref.read(voiceSettingsProvider.future);
        final c = ref.read(voiceControllerProvider.notifier);
        final on = s.wakeWord && s.shopMode && s.engine == SpeechEngineId.vosk;
        c.keepModelLoaded = on;
        if (!on && _spotter == null) break;
        final spotter = _spotter ??= WakeWordSpotter(await ref.read(modelManagerProvider.future));
        c.beforeListen = spotter.stop;
        final st = ref.read(voiceControllerProvider);
        final want = on && !c.isBusy && st is! VoiceListening && st is! VoiceThinking && await ShopService.isRunning;
        if (want && !spotter.isRunning) {
          final msg = await spotter.start(s.language, _onWake);
          if (msg != null) AppLog.warn('Wake phrase not listening: $msg');
        } else if (!want && spotter.isRunning) {
          await spotter.stop();
        }
      } while (_resync && mounted);
    } catch (e, st) {
      AppLog.error('Wake phrase sync failed', e, st);
    } finally {
      _syncing = false;
    }
  }

  void _onWake() {
    unawaited(() async {
      try {
        await const DeviceNative().beep();
      } catch (_) {}
      final bridge = _bridge;
      if (bridge != null) {
        await bridge.speak();
      } else {
        await ref.read(voiceControllerProvider.notifier).listen(trigger: VoiceTrigger.notification);
      }
      await _syncWake();
    }());
  }

  /// The user had opened the shop but the service is gone (killed by the
  /// system, or the phone restarted). Offer it back; never restart silently.
  Future<void> _checkPaused() async {
    try {
      final s = await ref.read(voiceSettingsProvider.future);
      final paused = s.shopMode && !await ShopService.isRunning;
      if (mounted && paused != _paused) setState(() => _paused = paused);
    } catch (e) {
      AppLog.warn('Pause check failed: $e');
    }
  }

  Future<void> _resume() async {
    final msg = await ShopService.start();
    if (!mounted) return;
    if (msg != null) {
      ref.read(voiceControllerProvider.notifier).showMessage(msg);
    } else {
      setState(() => _paused = false);
    }
  }

  Future<void> _closeShop() async {
    await ref.read(voiceSettingsProvider.notifier).change((s) => s.copyWith(shopMode: false));
    if (mounted) setState(() => _paused = false);
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(voiceSettingsProvider, (_, _) => unawaited(_syncWake()));
    ref.listen(voiceControllerProvider, (prev, next) {
      if (prev.runtimeType != next.runtimeType) unawaited(_syncWake());
    });
    ref.listen(voiceNavigationProvider, (_, to) {
      if (to == null) return;
      ref.read(voiceNavigationProvider.notifier).done();
      ref.read(routerProvider).push(to);
    });
    final settings = ref.watch(voiceSettingsProvider).value;
    final voice = ref.watch(voiceControllerProvider);
    final size = MediaQuery.sizeOf(context);
    final pad = MediaQuery.paddingOf(context);
    final bubble = _bubble ?? Offset(size.width - 76, size.height - pad.bottom - 170);

    return Stack(children: [
      Positioned.fill(child: widget.child),
      if (_paused)
        Positioned(
          left: 0,
          right: 0,
          top: 0,
          child: _PausedBanner(onResume: _resume, onClose: _closeShop),
        ),
      if (voice is! VoiceIdle)
        Positioned(left: 0, right: 0, bottom: 0, child: VoiceCard(state: voice)),
      if (settings?.showBubble ?? true)
        Positioned(
          left: bubble.dx.clamp(4.0, size.width - 68),
          top: bubble.dy.clamp(pad.top + 4, size.height - 68),
          child: GestureDetector(
            onPanUpdate: (d) => setState(() => _bubble = bubble + d.delta),
            child: VoiceMicButton(state: voice, size: 64),
          ),
        ),
    ]);
  }
}

class _PausedBanner extends StatelessWidget {
  const _PausedBanner({required this.onResume, required this.onClose});
  final VoidCallback onResume;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.tertiaryContainer,
      elevation: 4,
      child: SafeArea(
        bottom: false,
        child: InkWell(
          onTap: onResume,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 10, 4, 10),
            child: Row(children: [
              Icon(Icons.mic_off, color: cs.onTertiaryContainer),
              const SizedBox(width: 12),
              Expanded(
                child: Text('Voice paused, tap to resume',
                    style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: cs.onTertiaryContainer)),
              ),
              TextButton(onPressed: onClose, child: const Text('Close shop')),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Round mic: tap to speak, tap again to stop. Shows the input level.
class VoiceMicButton extends ConsumerWidget {
  const VoiceMicButton({super.key, required this.state, this.size = 64});
  final VoiceState state;
  final double size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final listening = state is VoiceListening;
    final thinking = state is VoiceThinking;
    final level = state is VoiceListening ? (state as VoiceListening).level : 0.0;
    return Semantics(
      button: true,
      label: listening ? 'Stop listening' : 'Speak a command',
      child: GestureDetector(
        onTap: () => ref.read(voiceControllerProvider.notifier).listen(),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: listening ? cs.error : cs.primary,
            boxShadow: [
              BoxShadow(
                color: (listening ? cs.error : Colors.black).withValues(alpha: listening ? 0.45 : 0.3),
                blurRadius: 6 + 18 * level,
                spreadRadius: 10 * level,
              ),
            ],
          ),
          child: thinking
              ? Padding(
                  padding: EdgeInsets.all(size * 0.28),
                  child: CircularProgressIndicator(strokeWidth: 3, color: cs.onPrimary),
                )
              : Icon(listening ? Icons.stop : Icons.mic, color: listening ? cs.onError : cs.onPrimary, size: size * 0.5),
        ),
      ),
    );
  }
}

/// Result / question card at the bottom of the screen.
class VoiceCard extends ConsumerWidget {
  const VoiceCard({super.key, required this.state});
  final VoiceState state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.read(voiceControllerProvider.notifier);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    const big = TextStyle(fontSize: 20, fontWeight: FontWeight.w700);
    const body = TextStyle(fontSize: 17);
    Widget heard(String h) => h.isEmpty
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text('Heard: "$h"', style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
          );
    void go(String to) {
      c.dismiss();
      ref.read(routerProvider).push(to);
    }

    final Widget content = switch (state) {
      VoiceIdle() => const SizedBox.shrink(),
      VoiceListening(:final partial) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Icon(Icons.mic, color: cs.error),
            const SizedBox(width: 8),
            const Expanded(child: Text('Listening…', style: big)),
            TextButton(onPressed: c.cancelListening, child: const Text('Cancel')),
          ]),
          const SizedBox(height: 4),
          Text(partial.isEmpty ? 'Say: "Dolo 650, das patta aaya"' : partial,
              style: body.copyWith(color: partial.isEmpty ? cs.onSurfaceVariant : null)),
        ]),
      VoiceThinking(:final heard) => Row(children: [
          const SizedBox(width: 24, height: 24, child: CircularProgressIndicator(strokeWidth: 3)),
          const SizedBox(width: 16),
          Expanded(child: Text(heard.isEmpty ? 'Understanding…' : '"$heard"', style: body)),
        ]),
      final VoiceApplied s => _AppliedBody(s: s),
      final VoiceChoose s => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          heard(s.heard),
          Text(s.question, style: big),
          const SizedBox(height: 8),
          for (final o in s.options)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                  alignment: Alignment.centerLeft,
                ),
                onPressed: () => c.choose(o.productId),
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(o.title, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600)),
                  Text(o.subtitle, style: TextStyle(fontSize: 15, color: cs.onSurfaceVariant)),
                ]),
              ),
            ),
          if (s.options.isEmpty) const Text('No matching medicine.', style: body),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(onPressed: c.dismiss, child: const Text('None of these')),
          ),
        ]),
      final VoiceConfirm s => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          heard(s.heard),
          Text(s.question, style: big),
          const SizedBox(height: 12),
          Row(children: [
            Expanded(child: OutlinedButton(onPressed: c.dismiss, child: const Text('No'))),
            const SizedBox(width: 12),
            Expanded(child: FilledButton(onPressed: s.onConfirm, child: Text(s.confirmLabel))),
          ]),
        ]),
      final VoiceAnswer s => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          heard(s.heard),
          Row(children: [
            Expanded(child: Text(s.title, style: big)),
            IconButton(onPressed: c.dismiss, icon: const Icon(Icons.close), tooltip: null),
          ]),
          if (s.rows.isEmpty) Text(s.spoken, style: body),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.4),
            child: ListView(shrinkWrap: true, padding: EdgeInsets.zero, children: [
              for (final r in s.rows)
                InkWell(
                  onTap: r.productId == null ? null : () => go('/stock/${r.productId}'),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(flex: 5, child: Text(r.title, style: body.copyWith(fontWeight: FontWeight.w600))),
                      const SizedBox(width: 8),
                      Expanded(flex: 6, child: Text(r.detail, style: body)),
                    ]),
                  ),
                ),
            ]),
          ),
          if (s.productId != null)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(onPressed: () => go('/stock/${s.productId}'), child: const Text('Open medicine')),
            ),
        ]),
      final VoiceMessage s => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (s.heard != null) heard(s.heard!),
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(s.isError ? Icons.error_outline : Icons.info_outline, color: s.isError ? cs.error : cs.primary),
            const SizedBox(width: 10),
            Expanded(child: Text(s.text, style: body)),
          ]),
          const SizedBox(height: 8),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(onPressed: c.dismiss, child: const Text('Close')),
            if (s.fix != null) ...[
              const SizedBox(width: 8),
              FilledButton(
                onPressed: () {
                  switch (s.fix!) {
                    case VoiceFix.openAppSettings:
                      c.dismiss();
                      unawaited(openAppSettings());
                    case VoiceFix.downloadModel || VoiceFix.openVoiceSettings:
                      go('/settings/voice');
                  }
                },
                child: Text(switch (s.fix!) {
                  VoiceFix.downloadModel => 'Download',
                  VoiceFix.openAppSettings => 'Open settings',
                  VoiceFix.openVoiceSettings => 'Voice settings',
                }),
              ),
            ],
          ]),
        ]),
    };

    return Material(
      elevation: 12,
      color: theme.cardColor,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 18, 12),
          // Keep clear of the bubble's default spot on the right.
          child: content,
        ),
      ),
    );
  }
}

class _AppliedBody extends ConsumerStatefulWidget {
  const _AppliedBody({required this.s});
  final VoiceApplied s;

  @override
  ConsumerState<_AppliedBody> createState() => _AppliedBodyState();
}

class _AppliedBodyState extends ConsumerState<_AppliedBody> with SingleTickerProviderStateMixin {
  late final AnimationController _t = AnimationController(vsync: this, duration: kUndoWindow)..forward();
  bool _undoing = false;

  @override
  void dispose() {
    _t.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.s;
    final cs = Theme.of(context).colorScheme;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.check_circle, color: Colors.green.shade700, size: 30),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.title, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 2),
            Text(s.productLine, style: const TextStyle(fontSize: 16)),
            Text(s.stockLine, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
            if (s.note != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(s.note!, style: TextStyle(fontSize: 14, color: cs.tertiary)),
              ),
          ]),
        ),
        const SizedBox(width: 8),
        FilledButton.tonal(
          onPressed: _undoing
              ? null
              : () async {
                  setState(() => _undoing = true);
                  await s.undo();
                },
          child: const Text('Undo', style: TextStyle(fontSize: 18)),
        ),
      ]),
      const SizedBox(height: 10),
      AnimatedBuilder(
        animation: _t,
        builder: (_, _) => LinearProgressIndicator(value: 1 - _t.value, minHeight: 3),
      ),
    ]);
  }
}

/// Home screen: big "tap to speak" and the Start/Close shop button.
class HomeVoicePanel extends ConsumerStatefulWidget {
  const HomeVoicePanel({super.key});

  @override
  ConsumerState<HomeVoicePanel> createState() => _HomeVoicePanelState();
}

class _HomeVoicePanelState extends ConsumerState<HomeVoicePanel> with WidgetsBindingObserver {
  bool? _open;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_refresh());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_refresh());
  }

  Future<void> _refresh() async {
    final r = await ShopService.isRunning;
    if (mounted) setState(() => _open = r);
  }

  Future<void> _toggle() async {
    final n = ref.read(voiceSettingsProvider.notifier);
    if (_open == true) {
      await ShopService.stop();
      await n.change((s) => s.copyWith(shopMode: false));
    } else {
      final msg = await ShopService.start();
      if (msg != null) {
        ref.read(voiceControllerProvider.notifier).showMessage(msg, isError: true);
      } else {
        final s = await n.change((s) => s.copyWith(shopMode: true));
        if (!s.batteryPromptShown && !await ShopService.ignoringBatteryOptimizations) {
          await n.change((s) => s.copyWith(batteryPromptShown: true));
          // First start: guide the user to keep the app alive (see Voice settings).
          ref.read(voiceNavigationProvider.notifier).go('/settings/voice');
        }
      }
    }
    await _refresh();
  }

  @override
  Widget build(BuildContext context) {
    final voice = ref.watch(voiceControllerProvider);
    final cs = Theme.of(context).colorScheme;
    return Card(
      color: cs.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(children: [
          VoiceMicButton(state: voice, size: 56),
          const SizedBox(width: 14),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text('Tap and speak', style: TextStyle(fontSize: 19, fontWeight: FontWeight.w700, color: cs.onPrimaryContainer)),
              Text('"Dolo 650 das patta aaya"', style: TextStyle(fontSize: 15, color: cs.onPrimaryContainer)),
              const SizedBox(height: 8),
              _open == true
                  ? OutlinedButton.icon(
                      onPressed: _toggle, icon: const Icon(Icons.storefront), label: const Text('Close shop'))
                  : FilledButton.icon(
                      onPressed: _open == null ? null : _toggle,
                      icon: const Icon(Icons.storefront),
                      label: const Text('Start shop')),
            ]),
          ),
        ]),
      ),
    );
  }
}
