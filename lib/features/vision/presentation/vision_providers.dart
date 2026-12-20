import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../../app/providers.dart';
import '../../purchase/data/invoice_importer.dart';
import '../../voice/presentation/voice_providers.dart';
import '../data/strip_reader.dart';
import '../data/vision_services.dart';

final textReaderProvider = Provider<TextReader>((ref) {
  final r = MlKitTextReader();
  ref.onDispose(r.close);
  return r;
});

final imageBarcodeReaderProvider = Provider<ImageBarcodeReader>((ref) => MobileScannerImageReader());

final photoStoreProvider = FutureProvider<PhotoStore>(
  (ref) async => PhotoStore((await getApplicationSupportDirectory()).path),
);

final invoiceImporterProvider = Provider<InvoiceImporter>((ref) => InvoiceImporter(
      db: ref.watch(databaseProvider),
      products: ref.watch(productRepositoryProvider),
      inventory: ref.watch(inventoryServiceProvider),
      voice: ref.watch(voiceRepositoryProvider),
      parties: ref.watch(partyRepositoryProvider),
      reader: ref.watch(textReaderProvider),
    ));

final stripReaderProvider = Provider<StripReader>((ref) => StripReader(
      products: ref.watch(productRepositoryProvider),
      voice: ref.watch(voiceRepositoryProvider),
      text: ref.watch(textReaderProvider),
      barcodes: ref.watch(imageBarcodeReaderProvider),
    ));
