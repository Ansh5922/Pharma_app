import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../../core/log/app_log.dart';
import '../../../core/ui/feedback.dart';
import '../data/vision_services.dart';
import 'vision_providers.dart';

/// Takes a photo with the phone's camera app (or picks one) and keeps a copy
/// in app storage. Returns the kept path, or null (cancelled / failed, with
/// the reason already shown).
///
/// The phone's camera app is used instead of an in-app camera: it is better
/// at focus and light on cheap phones, and it adds no size to our app. On a
/// low-memory phone Android may close our app while the camera is open; call
/// [recoverLostPhoto] when the screen opens again.
Future<String?> takePhoto(BuildContext context, WidgetRef ref, {required String kind, bool gallery = false}) async {
  final XFile? f;
  try {
    f = await ImagePicker().pickImage(
      source: gallery ? ImageSource.gallery : ImageSource.camera,
      maxWidth: 3000,
      maxHeight: 3000,
      imageQuality: 88,
      requestFullMetadata: false,
    );
  } on PlatformException catch (e) {
    AppLog.warn('Photo failed: ${e.code} ${e.message}');
    if (!context.mounted) return null;
    if (e.code.contains('access_denied') || e.code.contains('permission')) {
      final open = await confirm(
        context,
        'Camera is not allowed',
        'Allow the camera for ChemistVoice in the phone settings to take photos. '
            'You can also choose a photo from the gallery.',
        ok: 'Open settings',
        cancel: 'Not now',
      );
      if (open) await openAppSettings();
    } else {
      showError(context, 'Could not open the camera. Try again, or choose a photo from the gallery.');
    }
    return null;
  }
  if (f == null || !context.mounted) return null;
  return _keep(context, ref, f.path, kind);
}

Future<String?> _keep(BuildContext context, WidgetRef ref, String path, String kind) async {
  try {
    final store = await ref.read(photoStoreProvider.future);
    return await store.keep(path, kind);
  } on VisionException catch (e) {
    if (context.mounted) showError(context, e.message);
    return null;
  }
}

/// A photo taken just before Android closed the app (camera open, low memory).
Future<String?> recoverLostPhoto(BuildContext context, WidgetRef ref, {required String kind}) async {
  if (!Platform.isAndroid) return null;
  try {
    final r = await ImagePicker().retrieveLostData();
    final f = r.file;
    if (r.isEmpty || f == null || !context.mounted) return null;
    AppLog.info('Recovered a photo taken before the app was closed');
    return await _keep(context, ref, f.path, kind);
  } catch (e) {
    AppLog.warn('retrieveLostData failed: $e');
    return null;
  }
}

/// Thumbnail of a kept photo; tap to view full screen with zoom.
class PhotoEvidenceTile extends StatelessWidget {
  const PhotoEvidenceTile({super.key, required this.path, this.label = 'Photo'});
  final String path;
  final String label;

  @override
  Widget build(BuildContext context) {
    final file = File(path);
    final exists = file.existsSync();
    return ListTile(
      leading: SizedBox(
        width: 56,
        height: 56,
        child: exists
            ? ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: Image.file(file, fit: BoxFit.cover, cacheWidth: 160,
                    errorBuilder: (_, _, _) => const Icon(Icons.broken_image)),
              )
            : const Icon(Icons.image_not_supported),
      ),
      title: Text(label),
      subtitle: Text(exists ? 'Tap to view' : 'Photo file is missing'),
      onTap: exists ? () => showPhoto(context, path) : null,
    );
  }
}

Future<void> showPhoto(BuildContext context, String path) =>
    Navigator.of(context).push(MaterialPageRoute<void>(
      builder: (_) => Scaffold(
        backgroundColor: Colors.black,
        appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
        body: InteractiveViewer(
          maxScale: 6,
          child: Center(child: Image.file(File(path), errorBuilder: (_, _, _) => const Icon(Icons.broken_image))),
        ),
      ),
    ));
