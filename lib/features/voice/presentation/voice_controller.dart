import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:uuid/uuid.dart';

import '../../../app/providers.dart';
import '../../../core/audit/audit_logger.dart';
import '../../../core/dates.dart';
import '../../../core/db/enums.dart';
import '../../../core/log/app_log.dart';
import '../../../core/text_normalizer.dart';
import '../../inventory/data/inventory_service.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/pack_units.dart';
import '../data/model_manager.dart';
import '../data/speech_engine.dart';
import '../data/voice_repository.dart';
import '../domain/voice_intent.dart';
import '../domain/voice_interpreter.dart';
import '../domain/voice_settings.dart';
import 'voice_providers.dart';

const _uuid = Uuid();

/// How long the "Added ... [Undo]" card stays.
const kUndoWindow = Duration(seconds: 4);

/// Speech models are freed after this much idle time.
const kEngineIdleRelease = Duration(seconds: 60);

// ============================================================ state

sealed class VoiceState {
  const VoiceState();
}

class VoiceIdle extends VoiceState {
  const VoiceIdle();
}

class VoiceListening extends VoiceState {
  const VoiceListening({this.level = 0, this.partial = ''});
  final double level;
  final String partial;
}

class VoiceThinking extends VoiceState {
  const VoiceThinking(this.heard);
  final String heard;
}

/// A stock change was written. Undo is offered for [kUndoWindow].
class VoiceApplied extends VoiceState {
  const VoiceApplied({
    required this.heard,
    required this.title,
    required this.productLine,
    required this.stockLine,
    required this.undo,
    this.note,
  });
  final String heard;

  /// "Added 10 strips Dolo 650"
  final String title;

  /// "Dolo 650 · Tablet"
  final String productLine;

  /// "Stock now: 3 boxes 4 strips"
  final String stockLine;

  /// "Batch not checked: verify batch and expiry" etc.
  final String? note;
  final Future<void> Function() undo;
}

class VoiceOption {
  const VoiceOption({required this.productId, required this.title, required this.subtitle, required this.score});
  final int productId;
  final String title;
  final String subtitle;
  final double score;
}

/// Not sure: the user taps one of the top 3 (or cancels).
class VoiceChoose extends VoiceState {
  const VoiceChoose({required this.heard, required this.question, required this.options, required this.interpretation});
  final String heard;

  /// "Add 10 strips of which medicine?"
  final String question;
  final List<VoiceOption> options;
  final Interpretation interpretation;
}

/// Asks before a write that has no product card (undo by voice).
class VoiceConfirm extends VoiceState {
  const VoiceConfirm({required this.heard, required this.question, required this.confirmLabel, required this.onConfirm});
  final String heard;
  final String question;
  final String confirmLabel;
  final Future<void> Function() onConfirm;
}

class AnswerRow {
  const AnswerRow(this.title, this.detail, {this.productId});
  final String title;
  final String detail;
  final int? productId;
}

/// Read-only answer (voice search).
class VoiceAnswer extends VoiceState {
  const VoiceAnswer({required this.heard, required this.title, required this.rows, required this.spoken, this.productId});
  final String heard;
  final String title;
  final List<AnswerRow> rows;
  final String spoken;
  final int? productId;
}

enum VoiceFix { downloadModel, openAppSettings, openVoiceSettings }

class VoiceMessage extends VoiceState {
  const VoiceMessage(this.text, {this.heard, this.fix, this.isError = false});
  final String text;
  final String? heard;
  final VoiceFix? fix;
  final bool isError;
}

/// The bill screen registers itself so "2 patta Dolo becha" adds a bill
/// line instead of a quick sale while a bill is open.
abstract interface class VoiceSaleTarget {
  /// Adds [qtyBase] of the product, shown as [level] when whole. Returns an undo.
  Future<Future<void> Function()> addToBill(int productId, PackLevel level, int qtyBase);
}

/// What started a listen: a tap in the app, or the notification "Speak"
/// button while the app is in the background.
enum VoiceTrigger { app, notification }

/// Timing for the debug screen.
class VoiceTiming {
  const VoiceTiming({this.decodeMs = 0, this.matchMs = 0, this.answerMs = 0});
  final int decodeMs;
  final int matchMs;

  /// End of speech to card on screen.
  final int answerMs;
}

// ============================================================ controller

class VoiceController extends Notifier<VoiceState> {
  final _engines = <SpeechEngineId, SpeechEngine>{};
  SpeechEngine? _active;
  Timer? _dismiss;
  Timer? _idle;
  VoiceSaleTarget? saleTarget;
  VoiceTiming lastTiming = const VoiceTiming();
  bool _busy = false;

  /// Set by the wake-phrase listener: frees the microphone before a command.
  Future<void> Function()? beforeListen;

  /// While the wake phrase is on, the Vosk model must stay loaded (unloading
  /// it would also close the wake recognizer).
  bool keepModelLoaded = false;

  @override
  VoiceState build() {
    ref.onDispose(() {
      _dismiss?.cancel();
      _idle?.cancel();
      for (final e in _engines.values) {
        unawaited(e.release());
      }
    });
    return const VoiceIdle();
  }

  VoiceRepository get _repo => ref.read(voiceRepositoryProvider);
  ProductRepository get _products => ref.read(productRepositoryProvider);

  bool get isBusy => _busy;

  Future<SpeechEngine> engine(SpeechEngineId id) async {
    final existing = _engines[id];
    if (existing != null) return existing;
    final models = await ref.read(modelManagerProvider.future);
    return _engines[id] = ref.read(speechEngineFactoryProvider)(id, models);
  }

  void _set(VoiceState s, {Duration? autoDismiss}) {
    _dismiss?.cancel();
    state = s;
    if (autoDismiss != null) _dismiss = Timer(autoDismiss, dismiss);
  }

  void showMessage(String text, {bool isError = false}) =>
      _set(VoiceMessage(text, isError: isError), autoDismiss: const Duration(seconds: 6));

  void dismiss() {
    _dismiss?.cancel();
    if (state is VoiceListening || state is VoiceThinking) return;
    state = const VoiceIdle();
  }

  /// Mic button / bubble / notification. Tapping again while listening stops
  /// and decodes what was said so far.
  Future<void> listen({VoiceTrigger trigger = VoiceTrigger.app}) async {
    if (state is VoiceListening) {
      await _active?.stop();
      return;
    }
    if (_busy) return;
    _busy = true;
    _idle?.cancel();
    unawaited(ref.read(speakerProvider).stop());
    try {
      final settings = await ref.read(voiceSettingsProvider.future);
      final problem = await _checkReady(settings, trigger);
      if (problem != null) {
        _set(problem, autoDismiss: const Duration(seconds: 8));
        return;
      }
      await _freeMic();
      final text = await _transcribe(settings, restricted: settings.restrictVocabulary);
      if (text != null) await handleTranscript(text.$1, asrConfidence: text.$2, clipPath: text.$3, trigger: trigger);
    } catch (e, st) {
      AppLog.error('Voice failed', e, st);
      _set(const VoiceMessage('Voice stopped unexpectedly. Please try again.', isError: true),
          autoDismiss: const Duration(seconds: 6));
    } finally {
      _busy = false;
      _active = null;
      _idle = Timer(kEngineIdleRelease, releaseEngines);
    }
  }

  Future<void> _freeMic() async {
    try {
      await beforeListen?.call();
    } catch (e) {
      AppLog.warn('Could not pause wake phrase: $e');
    }
  }

  void cancelListening() {
    unawaited(_active?.cancel());
    state = const VoiceIdle();
  }

  Future<void> releaseEngines() async {
    for (final e in _engines.entries) {
      if (keepModelLoaded && e.key == SpeechEngineId.vosk) continue;
      await e.value.release();
    }
    AppLog.info('Voice engines released after idle');
  }

  Future<VoiceMessage?> _checkReady(VoiceSettings s, VoiceTrigger trigger) async {
    if (s.engine == SpeechEngineId.vosk) {
      final models = await ref.read(modelManagerProvider.future);
      final spec = kVoskModels[s.language]!;
      if (await models.installedPath(spec) == null) {
        return VoiceMessage(
          'Voice needs a one-time download of the ${s.language.label} model (${spec.sizeLabel}).',
          fix: VoiceFix.downloadModel,
        );
      }
    } else {
      final st = await (await engine(s.engine)).status();
      if (st is EngineUnavailable) return VoiceMessage(st.reason, fix: VoiceFix.openVoiceSettings, isError: true);
    }
    var mic = await Permission.microphone.status;
    if (!mic.isGranted && trigger == VoiceTrigger.app && !mic.isPermanentlyDenied) {
      mic = await Permission.microphone.request();
    }
    if (!mic.isGranted) {
      return const VoiceMessage(
        'Microphone permission is off. Allow it in the phone settings to use voice.',
        fix: VoiceFix.openAppSettings,
        isError: true,
      );
    }
    return null;
  }

  /// Listens once; returns (text, confidence, clip) or null after showing an error.
  Future<(String, double?, String?)?> _transcribe(VoiceSettings settings, {required bool restricted}) async {
    final e = await engine(settings.engine);
    _active = e;
    final vocab = restricted && e.id == SpeechEngineId.vosk
        ? await ref.read(voiceVocabularyProvider(settings.language).future)
        : const <String>[];
    final paths = await ref.read(voicePathsProvider.future);
    state = const VoiceListening();
    var partial = '';
    await for (final ev in e.listenOnce(language: settings.language, vocabulary: vocab, clipDir: paths.clips)) {
      switch (ev) {
        case SpeechListening():
          state = const VoiceListening();
        case SpeechLevel(:final level):
          if (state is VoiceListening) state = VoiceListening(level: level, partial: partial);
        case SpeechPartial(:final text):
          partial = text;
          state = VoiceListening(level: (state as VoiceListening?)?.level ?? 0, partial: text);
        case SpeechProcessing():
          state = VoiceThinking(partial);
        case SpeechFinal(:final result):
          lastTiming = VoiceTiming(decodeMs: result.decodeMs);
          if (result.isEmpty) {
            _set(const VoiceMessage('I did not catch that. Tap the mic and speak again.'),
                autoDismiss: const Duration(seconds: 5));
            return null;
          }
          return (result.text, result.confidence, result.clipPath);
        case SpeechError(:final kind, :final message):
          _set(
            VoiceMessage(
              message,
              isError: kind != SpeechErrorKind.noSpeech,
              fix: switch (kind) {
                SpeechErrorKind.permissionDenied => VoiceFix.openAppSettings,
                SpeechErrorKind.modelMissing => VoiceFix.downloadModel,
                SpeechErrorKind.offlineUnavailable => VoiceFix.openVoiceSettings,
                _ => null,
              },
            ),
            autoDismiss: const Duration(seconds: 6),
          );
          return null;
      }
    }
    if (state is VoiceListening || state is VoiceThinking) state = const VoiceIdle();
    return null;
  }

  /// For "Teach a name": what the recogniser hears, without acting on it.
  /// Not restricted, so we learn the recogniser's own spelling of the name.
  Future<String?> transcribeOnly() async {
    if (_busy) return null;
    _busy = true;
    try {
      final settings = await ref.read(voiceSettingsProvider.future);
      final problem = await _checkReady(settings, VoiceTrigger.app);
      if (problem != null) {
        _set(problem, autoDismiss: const Duration(seconds: 8));
        return null;
      }
      await _freeMic();
      final r = await _transcribe(settings, restricted: false);
      if (state is VoiceListening || state is VoiceThinking) state = const VoiceIdle();
      return r?.$1;
    } finally {
      _busy = false;
      _active = null;
      _idle?.cancel();
      _idle = Timer(kEngineIdleRelease, releaseEngines);
    }
  }

  // ---------------------------------------------------------- understanding

  /// Parses, matches and acts on what was heard (also used by tests and the
  /// debug screen with typed text).
  Future<void> handleTranscript(
    String text, {
    double? asrConfidence,
    String? clipPath,
    VoiceTrigger trigger = VoiceTrigger.app,
  }) async {
    final started = DateTime.now();
    state = VoiceThinking(text);
    final worker = await ref.read(interpreterWorkerProvider.future);
    final i = await worker.interpret(text, billOpen: saleTarget != null);
    final matchMs = DateTime.now().difference(started).inMilliseconds;
    final cmd = i.command;
    final evidence = Evidence(transcript: text, confidence: i.match.best?.score, path: clipPath);
    AppLog.info('Voice "$text" -> ${cmd.intent.name} qty=${cmd.qty} unit=${cmd.unit} '
        'product="${cmd.productPhrase}" best=${i.match.best} (${matchMs}ms)');

    try {
      await _act(i, evidence, asrConfidence);
    } on StockException catch (e) {
      _set(VoiceMessage(e.message, heard: text, isError: true), autoDismiss: const Duration(seconds: 8));
      await _say(e.message);
    }
    lastTiming = VoiceTiming(
      decodeMs: lastTiming.decodeMs,
      matchMs: matchMs,
      answerMs: lastTiming.decodeMs + DateTime.now().difference(started).inMilliseconds,
    );
  }

  Future<void> _act(Interpretation i, Evidence evidence, double? asrConfidence) async {
    final cmd = i.command;
    final heard = cmd.transcript;
    if (cmd.problem != null) {
      _set(VoiceMessage(cmd.problem!, heard: heard), autoDismiss: const Duration(seconds: 8));
      return;
    }
    switch (cmd.intent) {
      case VoiceIntent.unknown:
        _set(
          VoiceMessage('Sorry, I did not understand. Try: "Dolo 650, das patta aaya" or "Crocin kitna hai?"', heard: heard),
          autoDismiss: const Duration(seconds: 8),
        );
        return;
      case VoiceIntent.undoLast:
        await _proposeUndo(heard, evidence);
        return;
      case VoiceIntent.lowStockList:
        final rows = await _repo.lowStock();
        await _answerList(heard, 'Low stock', rows,
            empty: 'Nothing is running low.', spokenIntro: '${rows.length} medicines are low');
        return;
      case VoiceIntent.expiringList:
        final rows = await _repo.expiring();
        await _answerList(heard, 'Expiring in 3 months', rows,
            empty: 'Nothing expires in the next 3 months.', spokenIntro: '${rows.length} batches expire soon');
        return;
      default:
        break;
    }
    if (cmd.productTokens.isEmpty || i.match.candidates.isEmpty) {
      final what = cmd.productPhrase.isEmpty ? 'which medicine' : '"${cmd.productPhrase}"';
      _set(
        VoiceMessage(
          cmd.productPhrase.isEmpty
              ? 'Please say the medicine name too.'
              : 'I could not find $what in your medicines. Teach the name in Voice settings, or add the medicine.',
          heard: heard,
        ),
        autoDismiss: const Duration(seconds: 8),
      );
      return;
    }

    final best = i.match.best!;
    final confident = i.match.isConfident;
    if (!cmd.intent.isWrite) {
      if (confident) return _answerProduct(i, best.productId);
      return _choose(i, '${_questionFor(cmd)} Which one?');
    }
    if (cmd.intent == VoiceIntent.adjust) {
      return _choose(i, 'Adjust stock of which medicine? You will pick the batch next.');
    }
    // ADD / SELL
    final pack = await _products.packUnits(best.productId);
    final q = resolveQty(cmd, pack);
    if (confident && q.problem != null) {
      _set(VoiceMessage(q.problem!, heard: heard), autoDismiss: const Duration(seconds: 8));
      await _say(q.problem!);
      return;
    }
    if (VoiceInterpreter.canAutoApply(i, q, asrConfidence: asrConfidence)) {
      await _applyWrite(i, best.productId, evidence);
      return;
    }
    final qtyText = cmd.qty == null ? '' : ' ${cmd.qty}${cmd.unit == null ? '' : ' ${pluralUnit(cmd.unit!, 2)}'}';
    final verb = cmd.intent == VoiceIntent.addStock ? 'Add' : 'Sell';
    return _choose(i, '$verb$qtyText of which medicine?');
  }

  String _questionFor(ParsedCommand c) => switch (c.intent) {
        VoiceIntent.stockOf => 'Stock of which medicine?',
        VoiceIntent.locate => 'Where is which medicine?',
        VoiceIntent.priceOf => 'Price of which medicine?',
        VoiceIntent.substitutes => 'Substitutes for which medicine?',
        _ => 'Which medicine?',
      };

  Future<void> _choose(Interpretation i, String question) async {
    final options = <VoiceOption>[];
    for (final c in i.match.candidates.take(3)) {
      final f = await _repo.facts(c.productId);
      if (f == null) continue;
      options.add(VoiceOption(
        productId: c.productId,
        title: f.name,
        subtitle: '${_formLabel(f.product.form)} · ${f.stock <= 0 ? 'Out of stock' : 'Stock ${f.stockLabel}'}',
        score: c.score,
      ));
    }
    _set(VoiceChoose(heard: i.command.transcript, question: question, options: options, interpretation: i));
  }

  /// The user tapped [productId] on the choose card.
  Future<void> choose(int productId) async {
    final s = state;
    if (s is! VoiceChoose) return;
    final i = s.interpretation;
    final f = await _products.product(productId);
    if (f == null) return;
    if (VoiceInterpreter.shouldLearnAlias(i, productId, productSearchKey(f.name, f.strength))) {
      final phrase = i.command.productTokens.join(' ');
      try {
        await _repo.learnAlias(phrase, productId);
        ref.invalidate(voiceAliasesProvider);
      } catch (e, st) {
        AppLog.error('Could not save alias', e, st);
      }
    }
    final evidence = Evidence(transcript: i.command.transcript, confidence: 1.0, path: null);
    try {
      switch (i.command.intent) {
        case VoiceIntent.addStock || VoiceIntent.sell:
          final pack = await _products.packUnits(productId);
          final q = resolveQty(i.command, pack);
          if (q.qtyBase == null) {
            _set(VoiceMessage(q.problem!, heard: i.command.transcript), autoDismiss: const Duration(seconds: 8));
            return;
          }
          await _applyWrite(i, productId, evidence);
        case VoiceIntent.adjust:
          _set(VoiceMessage('Tap "Adjust" on the batch you want to change.', heard: i.command.transcript),
              autoDismiss: const Duration(seconds: 6));
          ref.read(voiceNavigationProvider.notifier).go('/stock/$productId');
        default:
          await _answerProduct(i, productId);
      }
    } on StockException catch (e) {
      _set(VoiceMessage(e.message, heard: i.command.transcript, isError: true), autoDismiss: const Duration(seconds: 8));
      await _say(e.message);
    }
  }

  // ---------------------------------------------------------- writes

  Future<void> _applyWrite(Interpretation i, int productId, Evidence evidence) async {
    final cmd = i.command;
    final pack = await _products.packUnits(productId);
    final q = resolveQty(cmd, pack);
    final qtyBase = q.qtyBase!;
    final f0 = await _repo.facts(productId);
    final name = f0?.name ?? 'medicine';
    final productLine = '$name · ${_formLabel(f0?.product.form ?? '')}';
    final opId = _uuid.v4();
    final actions = ref.read(voiceActionsProvider);

    if (cmd.intent == VoiceIntent.sell && saleTarget != null) {
      final undo = await saleTarget!.addToBill(productId, q.level, qtyBase);
      _set(
        VoiceApplied(
          heard: cmd.transcript,
          title: 'Added to bill: ${q.label} $name',
          productLine: productLine,
          stockLine: 'In stock: ${f0?.stockLabel ?? '-'}',
          undo: () async {
            await undo();
            _set(const VoiceMessage('Removed from bill'), autoDismiss: const Duration(seconds: 2));
          },
        ),
        autoDismiss: kUndoWindow,
      );
      await _say('${q.label} $name added to bill');
      return;
    }

    final StockOpResult r;
    if (cmd.intent == VoiceIntent.addStock) {
      r = await actions.addStock(opId: opId, productId: productId, qtyBase: qtyBase, evidence: evidence);
    } else {
      r = await actions.sell(
          opId: opId, productId: productId, qtyBase: qtyBase, pack: pack, level: q.level, evidence: evidence);
    }
    ref.invalidate(todaySalesProvider);
    final stock = r.newStockByProduct[productId] ?? 0;
    final stockLabel = stock <= 0 ? 'out of stock' : pack.format(stock);
    final added = cmd.intent == VoiceIntent.addStock;
    _set(
      VoiceApplied(
        heard: cmd.transcript,
        title: '${added ? 'Added' : 'Sold'} ${q.label} $name',
        productLine: productLine,
        stockLine: 'Stock now: $stockLabel',
        note: added ? 'Batch not checked: verify batch and expiry later' : null,
        undo: () => _undoOp(opId, evidence),
      ),
      autoDismiss: kUndoWindow,
    );
    await _say('${q.label} $name ${added ? 'added' : 'sold'}. Stock now $stockLabel.');
  }

  Future<void> _undoOp(String targetOpId, Evidence evidence) async {
    try {
      await ref.read(voiceActionsProvider).undo(opId: _uuid.v4(), targetOpId: targetOpId, evidence: evidence);
      ref.invalidate(todaySalesProvider);
      _set(const VoiceMessage('Undone'), autoDismiss: const Duration(seconds: 2));
    } on StockException catch (e) {
      _set(VoiceMessage(e.message, isError: true), autoDismiss: const Duration(seconds: 5));
    }
  }

  Future<void> _proposeUndo(String heard, Evidence evidence) async {
    final op = await ref.read(inventoryServiceProvider).lastUndoableOp();
    if (op == null) {
      _set(VoiceMessage('There is nothing to undo.', heard: heard), autoDismiss: const Duration(seconds: 5));
      return;
    }
    final names = <String>[];
    for (final pid in {for (final c in op.changes) c.productId}) {
      final p = await _products.product(pid);
      if (p != null) names.add(productDisplayName(p));
    }
    final what = '${_typeLabel(op.type)} of ${names.join(', ')} at ${formatDateTime(op.createdAt)}';
    _set(VoiceConfirm(
      heard: heard,
      question: 'Undo the last entry: $what?',
      confirmLabel: 'Undo it',
      onConfirm: () => _undoOp(op.opId, evidence),
    ));
    await _say('Undo $what?');
  }

  static String _typeLabel(MovementType t) => switch (t) {
        MovementType.purchase => 'stock added',
        MovementType.sale => 'bill',
        MovementType.quickSale => 'sale',
        MovementType.adjustment => 'adjustment',
        MovementType.returned => 'return',
        MovementType.undo => 'undo',
      };

  // ---------------------------------------------------------- answers

  Future<void> _answerProduct(Interpretation i, int productId) async {
    final f = await _repo.facts(productId);
    if (f == null) return;
    final heard = i.command.transcript;
    final name = f.name;
    switch (i.command.intent) {
      case VoiceIntent.locate:
        final where = f.product.rack.trim();
        final spoken = where.isEmpty ? 'No rack is saved for $name.' : '$name is in $where.';
        await _answer(heard, name, [
          AnswerRow('Rack', where.isEmpty ? 'Not saved yet' : where),
          AnswerRow('Stock', f.stockLabel),
        ], spoken, productId);
      case VoiceIntent.priceOf:
        await _answer(heard, name, [
          AnswerRow('MRP', f.mrpLabel),
          AnswerRow('Stock', f.stockLabel),
        ], f.mrpPaise == null ? 'No MRP saved for $name.' : '$name, ${f.mrpLabel}.', productId);
      case VoiceIntent.substitutes:
        final rows = await _repo.substitutes(productId);
        await _answer(
          heard,
          'Same salt as $name',
          [for (final r in rows) AnswerRow(r.title, r.detail, productId: r.productId)],
          rows.isEmpty
              ? 'No other medicine with the same salt.'
              : 'Substitutes: ${rows.take(3).map((r) => r.title).join(', ')}.',
          productId,
        );
      default: // stockOf
        await _answer(heard, name, [
          AnswerRow('Stock', f.stockLabel),
          if (f.expiredStock > 0) AnswerRow('Expired', '${f.pack.format(f.expiredStock)} (cannot sell)'),
          if (f.nearestExpiry != null) AnswerRow('Next expiry', formatExpiry(f.nearestExpiry)),
          if (f.product.rack.trim().isNotEmpty) AnswerRow('Rack', f.product.rack.trim()),
        ], '$name: ${f.stockLabel}.', productId);
    }
  }

  Future<void> _answerList(String heard, String title, List<ListRow> rows,
      {required String empty, required String spokenIntro}) async {
    await _answer(
      heard,
      title,
      [for (final r in rows) AnswerRow(r.title, r.detail, productId: r.productId)],
      rows.isEmpty ? empty : '$spokenIntro: ${rows.take(3).map((r) => r.title).join(', ')}.',
      null,
    );
  }

  Future<void> _answer(String heard, String title, List<AnswerRow> rows, String spoken, int? productId) async {
    _set(VoiceAnswer(heard: heard, title: title, rows: rows, spoken: spoken, productId: productId),
        autoDismiss: const Duration(seconds: 15));
    await _say(spoken);
  }

  Future<void> _say(String text) async {
    final s = await ref.read(voiceSettingsProvider.future);
    if (!s.readBack) return;
    unawaited(ref.read(speakerProvider).say(text, s.language));
  }

  static String _formLabel(String form) =>
      form.isEmpty ? 'Medicine' : '${form[0].toUpperCase()}${form.substring(1)}';
}

final voiceControllerProvider = NotifierProvider<VoiceController, VoiceState>(VoiceController.new);

/// One-shot navigation requests from voice (the overlay has no Navigator).
class VoiceNavigation extends Notifier<String?> {
  @override
  String? build() => null;
  void go(String location) => state = location;
  void done() => state = null;
}

final voiceNavigationProvider = NotifierProvider<VoiceNavigation, String?>(VoiceNavigation.new);
