import 'dart:io';
import 'dart:isolate';

import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:path/path.dart' as p;
import 'package:voice_native/voice_native.dart';

import '../../../core/log/app_log.dart';
import '../../inventory/domain/product_search.dart';
import '../../voice/domain/voice_matcher.dart';
import '../domain/ocr_models.dart';

class VisionException implements Exception {
  const VisionException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// On-device text recognition.
abstract class TextReader {
  Future<OcrPage> read(String imagePath);
  Future<void> close();
}

/// Google ML Kit, Latin script, bundled model (works offline from install).
/// Recognition runs in ML Kit's own native threads, not on the UI thread.
class MlKitTextReader implements TextReader {
  TextRecognizer? _r;

  @override
  Future<OcrPage> read(String imagePath) async {
    final r = _r ??= TextRecognizer(script: TextRecognitionScript.latin);
    final RecognizedText t;
    try {
      t = await r.processImage(InputImage.fromFilePath(imagePath));
    } catch (e, st) {
      AppLog.error('Text recognition failed', e, st);
      throw const VisionException('Could not read the photo. Try again with more light.');
    }
    final words = <OcrWord>[
      for (final b in t.blocks)
        for (final l in b.lines)
          for (final e in l.elements)
            OcrWord(
              e.text,
              e.boundingBox.left,
              e.boundingBox.top,
              e.boundingBox.right,
              e.boundingBox.bottom,
              angle: e.angle ?? l.angle ?? 0,
            ),
    ];
    return OcrPage(words, text: t.text);
  }

  @override
  Future<void> close() async {
    await _r?.close();
    _r = null;
  }
}

/// Barcodes in a saved photo (no camera preview needed).
abstract class ImageBarcodeReader {
  Future<List<String>> read(String imagePath);
}

class MobileScannerImageReader implements ImageBarcodeReader {
  @override
  Future<List<String>> read(String imagePath) async {
    final c = MobileScannerController(autoStart: false);
    try {
      final r = await c.analyzeImage(imagePath);
      return [for (final b in r?.barcodes ?? const <Barcode>[]) ?b.rawValue];
    } catch (e) {
      // No barcode is a normal outcome; the photo is read as text instead.
      AppLog.info('No barcode in photo: $e');
      return const [];
    } finally {
      await c.dispose();
    }
  }
}

/// Keeps photos as evidence (purchases are audited with the photo path).
class PhotoStore {
  PhotoStore(this.rootDir, {this.device = const DeviceNative()});
  final String rootDir;
  final DeviceNative device;

  static const minFreeBytes = 30 * 1024 * 1024;

  /// Copies [picked] (in the cache, which Android may clear) to app storage.
  Future<String> keep(String picked, String kind) async {
    final dir = Directory(p.join(rootDir, 'photos'));
    await dir.create(recursive: true);
    try {
      final free = await device.freeBytes(dir.path);
      if (free > 0 && free < minFreeBytes) {
        throw const VisionException('Phone storage is almost full. Free some space, then take the photo again.');
      }
    } on VisionException {
      rethrow;
    } catch (_) {
      // Unknown free space: try anyway.
    }
    final ext = p.extension(picked).isEmpty ? '.jpg' : p.extension(picked);
    final target = p.join(dir.path, '${kind}_${DateTime.now().millisecondsSinceEpoch}$ext');
    try {
      await File(picked).copy(target);
    } on FileSystemException catch (e) {
      AppLog.error('Could not keep photo', e);
      throw const VisionException('Could not save the photo. Is the phone storage full?');
    }
    return target;
  }
}

/// Matches many names at once in a background isolate.
Future<List<VoiceMatchResult>> matchNamesInBackground(
  List<ProductSearchEntry> entries,
  Map<String, int> aliases,
  List<List<String>> names,
) {
  if (names.isEmpty) return Future.value(const []);
  return Isolate.run(() {
    final m = VoiceProductMatcher(entries, aliases: aliases);
    return [for (final n in names) n.isEmpty ? VoiceMatchResult.none : m.match(n)];
  }, debugName: 'name-matcher');
}
