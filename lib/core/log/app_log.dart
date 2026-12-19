import 'dart:io';

import 'package:flutter/foundation.dart';

/// Local log file (viewable in Settings). Never throws: logging must not be
/// able to crash the app.
class AppLog {
  AppLog._();

  static File? _file;
  static const _maxBytes = 512 * 1024;

  static String? get path => _file?.path;

  static Future<void> init(Directory dir) async {
    try {
      final logs = Directory('${dir.path}${Platform.pathSeparator}logs');
      if (!logs.existsSync()) logs.createSync(recursive: true);
      final f = File('${logs.path}${Platform.pathSeparator}app.log');
      if (f.existsSync() && f.lengthSync() > _maxBytes) {
        final old = File('${f.path}.1');
        if (old.existsSync()) old.deleteSync();
        f.renameSync(old.path);
      }
      _file = File('${logs.path}${Platform.pathSeparator}app.log');
    } catch (e) {
      debugPrint('AppLog init failed: $e');
    }
  }

  /// Routes framework, async and platform errors to the log instead of crashing.
  static void installGlobalHandlers() {
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      error('Flutter error', details.exception, details.stack);
    };
    PlatformDispatcher.instance.onError = (e, st) {
      error('Uncaught error', e, st);
      return true;
    };
  }

  static void info(String message) => _write('INFO', message);

  static void warn(String message, [Object? e]) => _write('WARN', e == null ? message : '$message: $e');

  static void error(String message, Object e, [StackTrace? st]) {
    _write('ERROR', '$message: $e${st == null ? '' : '\n$st'}');
  }

  static void _write(String level, String message) {
    final line = '${DateTime.now().toIso8601String()} $level $message\n';
    if (kDebugMode) debugPrint(line.trimRight());
    try {
      _file?.writeAsStringSync(line, mode: FileMode.append, flush: true);
    } catch (_) {
      // Disk full or file gone: nothing sensible to do.
    }
  }

  static Future<String> read() async {
    try {
      final f = _file;
      if (f == null || !f.existsSync()) return 'No log entries yet.';
      return await f.readAsString();
    } catch (e) {
      return 'Could not read the log: $e';
    }
  }
}
