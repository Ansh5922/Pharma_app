import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import '../../../core/audit/audit_logger.dart';
import '../../../core/db/enums.dart';
import '../../../core/log/app_log.dart';
import '../../inventory/data/inventory_service.dart';
import '../../inventory/domain/pack_units.dart';
import '../../inventory/domain/product_search.dart';
import '../domain/voice_interpreter.dart';
import '../domain/voice_matcher.dart';

/// Stock writes made by voice. Always source = voice, always with the
/// transcript, confidence and audio clip as evidence. Voice never chooses a
/// batch: ADD goes to the latest batch flagged "verify batch", SELL is FEFO.
class VoiceActions {
  const VoiceActions(this.inventory);
  final InventoryService inventory;

  Future<StockOpResult> addStock({
    required String opId,
    required int productId,
    required int qtyBase,
    required Evidence evidence,
  }) =>
      inventory.addStock(
        opId: opId,
        productId: productId,
        qtyBase: qtyBase,
        source: StockSource.voice,
        evidence: evidence,
      );

  Future<StockOpResult> sell({
    required String opId,
    required int productId,
    required int qtyBase,
    required PackUnits pack,
    required PackLevel level,
    required Evidence evidence,
  }) =>
      inventory.sell(
        opId: opId,
        productId: productId,
        qtyBase: qtyBase,
        source: StockSource.voice,
        type: MovementType.quickSale,
        unitLabel: pluralUnit(pack.base.name, 2),
        packSize: level.unitsPer,
        evidence: evidence,
      );

  /// Undo [targetOpId], or the user's last stock change.
  Future<StockOpResult> undo({required String opId, String? targetOpId, Evidence? evidence}) =>
      inventory.undo(opId: opId, targetOpId: targetOpId, source: StockSource.voice, evidence: evidence);
}

/// Deletes voice clips older than [days]. Transcripts stay in the audit log.
Future<int> purgeOldClips(Directory dir, {DateTime? now, int days = 90}) async {
  if (!await dir.exists()) return 0;
  final cutoff = (now ?? DateTime.now()).subtract(Duration(days: days));
  var n = 0;
  await for (final f in dir.list()) {
    if (f is! File || !f.path.endsWith('.wav')) continue;
    try {
      if ((await f.lastModified()).isBefore(cutoff)) {
        await f.delete();
        n++;
      }
    } catch (e) {
      AppLog.warn('Could not purge ${f.path}: $e');
    }
  }
  if (n > 0) AppLog.info('Purged $n voice clips older than $days days');
  return n;
}

/// Runs parsing + matching in a long-lived background isolate so the UI
/// never stutters (5,000 products take ~75 ms on a PC, several times that on
/// a budget phone). The product list is copied once, not per command.
class InterpreterWorker {
  InterpreterWorker._(this._isolate, this._commands, this._responses);

  final Isolate _isolate;
  final SendPort _commands;
  final ReceivePort _responses;
  final _pending = <int, Completer<Interpretation>>{};
  var _next = 0;
  bool _closed = false;

  static Future<InterpreterWorker> spawn(List<ProductSearchEntry> entries, Map<String, int> aliases) async {
    final responses = ReceivePort();
    final ready = Completer<SendPort>();
    late InterpreterWorker worker;
    responses.listen((msg) {
      if (msg is SendPort) {
        ready.complete(msg);
      } else if (msg is (int, Interpretation?, String?)) {
        final c = worker._pending.remove(msg.$1);
        if (c == null) return;
        if (msg.$2 != null) {
          c.complete(msg.$2);
        } else {
          c.completeError(StateError(msg.$3 ?? 'match failed'));
        }
      }
    });
    final isolate = await Isolate.spawn(_main, (responses.sendPort, entries, aliases), debugName: 'voice-matcher');
    worker = InterpreterWorker._(isolate, await ready.future, responses);
    return worker;
  }

  Future<Interpretation> interpret(String transcript, {bool billOpen = false}) {
    if (_closed) return Future.error(StateError('worker closed'));
    final id = _next++;
    final c = Completer<Interpretation>();
    _pending[id] = c;
    _commands.send((id, transcript, billOpen));
    return c.future;
  }

  void dispose() {
    if (_closed) return;
    _closed = true;
    _isolate.kill(priority: Isolate.immediate);
    _responses.close();
    for (final c in _pending.values) {
      c.completeError(StateError('worker closed'));
    }
    _pending.clear();
  }

  static void _main((SendPort, List<ProductSearchEntry>, Map<String, int>) args) {
    final (out, entries, aliases) = args;
    final matcher = VoiceProductMatcher(entries, aliases: aliases);
    const interpreter = VoiceInterpreter();
    final inbox = ReceivePort();
    out.send(inbox.sendPort);
    inbox.listen((msg) {
      final (id, text, billOpen) = msg as (int, String, bool);
      try {
        out.send((id, interpreter.interpret(text, matcher, billOpen: billOpen), null));
      } catch (e) {
        out.send((id, null, '$e'));
      }
    });
  }
}
