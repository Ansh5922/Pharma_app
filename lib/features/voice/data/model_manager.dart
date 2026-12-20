import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:voice_native/voice_native.dart';

import '../../../core/log/app_log.dart';
import 'speech_engine.dart';

/// A downloadable Vosk model (from alphacephei.com/vosk/models/model-list.json).
class VoskModelSpec {
  const VoskModelSpec({
    required this.name,
    required this.language,
    required this.url,
    required this.md5,
    required this.bytes,
  });

  final String name;
  final VoiceLanguage language;
  final String url;
  final String md5;
  final int bytes;

  String get sizeLabel => '${(bytes / (1024 * 1024)).round()} MB';
}

const kVoskModels = <VoiceLanguage, VoskModelSpec>{
  VoiceLanguage.hindi: VoskModelSpec(
    name: 'vosk-model-small-hi-0.22',
    language: VoiceLanguage.hindi,
    url: 'https://alphacephei.com/vosk/models/vosk-model-small-hi-0.22.zip',
    md5: '80f1265262c9a8a515f2707498e1b485',
    bytes: 44458845,
  ),
  VoiceLanguage.english: VoskModelSpec(
    name: 'vosk-model-small-en-in-0.4',
    language: VoiceLanguage.english,
    url: 'https://alphacephei.com/vosk/models/vosk-model-small-en-in-0.4.zip',
    md5: '62fd085f33c8c5fc01a235030e2a1fe3',
    bytes: 37573330,
  ),
};

class ModelDownloadException implements Exception {
  const ModelDownloadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class DownloadProgress {
  const DownloadProgress(this.received, this.total, this.stage);
  final int received;
  final int total;

  /// 'download', 'verify', 'unpack'
  final String stage;
  double get fraction => total <= 0 ? 0 : (received / total).clamp(0.0, 1.0);
}

/// Speech models live in app storage, downloaded once (the only network use
/// in the app). Interrupted downloads resume; a damaged file is never used.
class ModelManager {
  ModelManager(this.rootDir, {this.device = const DeviceNative(), HttpClient Function()? http})
      : _http = http ?? HttpClient.new;

  /// No data for this long = give up (the partial file is kept for resume).
  Duration stallTimeout = const Duration(seconds: 30);

  /// e.g. `<app support>/speech_models`
  final String rootDir;
  final DeviceNative device;
  final HttpClient Function() _http;

  String _dir(VoskModelSpec m) => p.join(rootDir, m.name);
  String _okFile(VoskModelSpec m) => p.join(_dir(m), '.chemistvoice_ok');

  /// Unpacked model directory, or null if not installed.
  Future<String?> installedPath(VoskModelSpec m) async =>
      await File(_okFile(m)).exists() ? _dir(m) : null;

  Future<void> delete(VoskModelSpec m) async {
    for (final path in [_dir(m), '${_dir(m)}.tmp']) {
      final d = Directory(path);
      if (await d.exists()) await d.delete(recursive: true);
    }
    for (final path in [_zip(m), '${_zip(m)}.part']) {
      final f = File(path);
      if (await f.exists()) await f.delete();
    }
  }

  String _zip(VoskModelSpec m) => p.join(rootDir, '${m.name}.zip');

  /// Downloads, verifies (MD5) and unpacks [m]. Safe to call again after a
  /// failure: the partial download is resumed.
  Future<String> install(VoskModelSpec m, {void Function(DownloadProgress)? onProgress, Completer<void>? cancel}) async {
    final existing = await installedPath(m);
    if (existing != null) return existing;
    await Directory(rootDir).create(recursive: true);

    // Zip + unpacked model + headroom.
    final need = m.bytes * 3;
    try {
      final free = await device.freeBytes(rootDir);
      if (free > 0 && free < need) {
        throw ModelDownloadException(
            'Not enough storage: the voice model needs about ${(need / (1024 * 1024)).round()} MB free. '
            'Free up space and try again.');
      }
    } on ModelDownloadException {
      rethrow;
    } catch (e) {
      AppLog.warn('Could not check free storage: $e');
    }

    final zip = File(_zip(m));
    if (!await zip.exists()) {
      await _download(m, onProgress, cancel);
    }

    onProgress?.call(DownloadProgress(0, 1, 'verify'));
    final digest = await md5.bind(zip.openRead()).first;
    if (digest.toString() != m.md5) {
      await zip.delete();
      throw const ModelDownloadException('The download was damaged. Please try again.');
    }

    onProgress?.call(DownloadProgress(0, 1, 'unpack'));
    final tmp = Directory('${_dir(m)}.tmp');
    if (await tmp.exists()) await tmp.delete(recursive: true);
    await tmp.create(recursive: true);
    final zipPath = zip.path, tmpPath = tmp.path;
    await Isolate.run(() => extractFileToDisk(zipPath, tmpPath, verify: true));

    // The zip holds one top folder named like the model.
    final inner = Directory(p.join(tmp.path, m.name));
    final source = await inner.exists() ? inner : tmp;
    if (!await File(p.join(source.path, 'conf', 'model.conf')).exists() &&
        !await Directory(p.join(source.path, 'am')).exists()) {
      await tmp.delete(recursive: true);
      throw const ModelDownloadException('The voice model file is not valid. Please try again.');
    }
    final target = Directory(_dir(m));
    if (await target.exists()) await target.delete(recursive: true);
    await source.rename(target.path);
    if (await tmp.exists()) await tmp.delete(recursive: true);
    await File(_okFile(m)).writeAsString(m.md5, flush: true);
    await zip.delete();
    AppLog.info('Speech model installed: ${m.name}');
    return target.path;
  }

  Future<void> _download(VoskModelSpec m, void Function(DownloadProgress)? onProgress, Completer<void>? cancel) async {
    final part = File('${_zip(m)}.part');
    var have = await part.exists() ? await part.length() : 0;
    if (have > m.bytes) {
      await part.delete();
      have = 0;
    }
    final client = _http()..connectionTimeout = const Duration(seconds: 20);
    IOSink? sink;
    try {
      final req = await client.getUrl(Uri.parse(m.url));
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      final res = await req.close();
      if (res.statusCode == HttpStatus.partialContent) {
        sink = part.openWrite(mode: FileMode.append);
      } else if (res.statusCode == HttpStatus.ok) {
        have = 0;
        sink = part.openWrite();
      } else {
        throw ModelDownloadException('Download failed (server said ${res.statusCode}). Try again later.');
      }
      var received = have;
      var lastReport = DateTime(0);
      // A stalled connection (shop Wi-Fi drops, no error) must not hang forever.
      await for (final chunk in res.timeout(stallTimeout)) {
        if (cancel?.isCompleted ?? false) {
          throw const ModelDownloadException('Download paused. Tap Download to continue.');
        }
        sink.add(chunk);
        received += chunk.length;
        final now = DateTime.now();
        if (now.difference(lastReport) > const Duration(milliseconds: 200)) {
          lastReport = now;
          onProgress?.call(DownloadProgress(received, m.bytes, 'download'));
        }
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (await part.length() != m.bytes) {
        throw const ModelDownloadException('The download stopped early. Tap Download to continue.');
      }
      await part.rename(_zip(m));
    } on SocketException {
      throw const ModelDownloadException('No internet. Connect once to download the voice model, then it works offline.');
    } on HttpException {
      throw const ModelDownloadException('The download was interrupted. Tap Download to continue.');
    } on TimeoutException {
      throw const ModelDownloadException('The connection timed out. Tap Download to continue.');
    } finally {
      await sink?.close();
      client.close(force: true);
    }
  }
}
