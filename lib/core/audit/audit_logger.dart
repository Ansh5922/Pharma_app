import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';

import '../db/app_database.dart';

const kGenesisHash =
    '0000000000000000000000000000000000000000000000000000000000000000';

/// Who/where is acting. Every write carries a user and device.
class ActorContext {
  const ActorContext({required this.userId, required this.deviceId});
  final int userId;
  final String deviceId;
}

/// Optional proof attached to a write (voice transcript/audio, invoice photo).
class Evidence {
  const Evidence({this.transcript, this.confidence, this.path});
  final String? transcript;
  final double? confidence;

  /// Audio clip (voice) or photo (image) path.
  final String? path;
}

class AuditEntryData {
  AuditEntryData({
    required this.action,
    required this.entity,
    required this.entityId,
    required this.source,
    this.before,
    this.after,
    this.evidence,
  });

  final String action;
  final String entity;
  final String entityId;
  final String source;
  final Object? before;
  final Object? after;
  final Evidence? evidence;
}

class ChainVerification {
  const ChainVerification(this.checked, this.firstBadId);
  final int checked;

  /// Id of the first row whose hash does not verify, or null if all good.
  final int? firstBadId;
  bool get ok => firstBadId == null;
}

/// Writes the tamper-evident audit chain. MUST be called inside the same
/// transaction as the change it describes (callers: InventoryService etc.).
class AuditLogger {
  AuditLogger(this.db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final AppDatabase db;
  final DateTime Function() _clock;

  static String canonical({
    required int userId,
    required String deviceId,
    required String action,
    required String entity,
    required String entityId,
    required String? beforeJson,
    required String? afterJson,
    required String source,
    required String? evidencePath,
    required String? transcript,
    required double? confidence,
    required int createdAtMs,
  }) =>
      jsonEncode([
        userId, deviceId, action, entity, entityId, beforeJson, afterJson,
        source, evidencePath, transcript, confidence, createdAtMs,
      ]);

  static String computeHash(String prevHash, String canonicalData) =>
      sha256.convert(utf8.encode(prevHash + canonicalData)).toString();

  Future<int> append(ActorContext actor, AuditEntryData e) async {
    final last = await (db.select(db.auditLog)
          ..orderBy([(a) => OrderingTerm.desc(a.id)])
          ..limit(1))
        .getSingleOrNull();
    final prev = last?.hash ?? kGenesisHash;
    final beforeJson = e.before == null ? null : jsonEncode(e.before);
    final afterJson = e.after == null ? null : jsonEncode(e.after);
    final conf = e.evidence?.confidence == null
        ? null
        : (e.evidence!.confidence! * 1000).round() / 1000;
    final createdAtMs = _clock().toUtc().millisecondsSinceEpoch;
    final data = canonical(
      userId: actor.userId,
      deviceId: actor.deviceId,
      action: e.action,
      entity: e.entity,
      entityId: e.entityId,
      beforeJson: beforeJson,
      afterJson: afterJson,
      source: e.source,
      evidencePath: e.evidence?.path,
      transcript: e.evidence?.transcript,
      confidence: conf,
      createdAtMs: createdAtMs,
    );
    return db.into(db.auditLog).insert(AuditLogCompanion.insert(
          prevHash: prev,
          hash: computeHash(prev, data),
          userId: actor.userId,
          deviceId: actor.deviceId,
          action: e.action,
          entity: e.entity,
          entityId: e.entityId,
          beforeJson: Value(beforeJson),
          afterJson: Value(afterJson),
          source: e.source,
          evidencePath: Value(e.evidence?.path),
          transcript: Value(e.evidence?.transcript),
          confidence: Value(conf),
          createdAtMs: createdAtMs,
        ));
  }

  /// Re-computes every hash in id order, in pages, and checks the links.
  Future<ChainVerification> verify({int pageSize = 500}) async {
    var prev = kGenesisHash;
    var lastId = 0;
    var checked = 0;
    while (true) {
      final rows = await (db.select(db.auditLog)
            ..where((a) => a.id.isBiggerThanValue(lastId))
            ..orderBy([(a) => OrderingTerm.asc(a.id)])
            ..limit(pageSize))
          .get();
      if (rows.isEmpty) break;
      for (final r in rows) {
        final data = canonical(
          userId: r.userId,
          deviceId: r.deviceId,
          action: r.action,
          entity: r.entity,
          entityId: r.entityId,
          beforeJson: r.beforeJson,
          afterJson: r.afterJson,
          source: r.source,
          evidencePath: r.evidencePath,
          transcript: r.transcript,
          confidence: r.confidence,
          createdAtMs: r.createdAtMs,
        );
        if (r.prevHash != prev || computeHash(prev, data) != r.hash) {
          return ChainVerification(checked, r.id);
        }
        prev = r.hash;
        lastId = r.id;
        checked++;
      }
    }
    return ChainVerification(checked, null);
  }
}
