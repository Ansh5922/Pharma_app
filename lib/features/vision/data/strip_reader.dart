import '../../../core/log/app_log.dart';
import '../../inventory/data/product_repository.dart';
import '../../inventory/domain/product_search.dart';
import '../../voice/data/voice_repository.dart';
import '../domain/invoice_parser.dart';
import '../domain/strip_parser.dart';
import 'vision_services.dart';

class StripSuggestion {
  const StripSuggestion(this.productId, this.name, this.score);
  final int productId;
  final String name;
  final double score;
}

/// What a strip / carton photo told us, to prefill the add-stock form.
class StripResult {
  const StripResult({
    required this.reading,
    this.barcode,
    this.barcodeProductId,
    this.suggestions = const [],
    this.confident = false,
  });

  final StripReading reading;

  /// Barcode found on the photo (plain EAN or GTIN from GS1 data).
  final String? barcode;

  /// Medicine already linked to that barcode.
  final int? barcodeProductId;
  final List<StripSuggestion> suggestions;

  /// The name match is clear (or the barcode is known).
  final bool confident;

  int? get productId => barcodeProductId ?? (suggestions.isEmpty ? null : suggestions.first.productId);
}

/// Barcode first; otherwise read the printed name, batch, expiry and MRP.
class StripReader {
  StripReader({required this.products, required this.voice, required this.text, required this.barcodes});
  final ProductRepository products;
  final VoiceRepository voice;
  final TextReader text;
  final ImageBarcodeReader barcodes;

  Future<StripResult> read(String photoPath, ProductSearchIndex index) async {
    String? code;
    int? codeProduct;
    var reading = const StripReading();
    for (final raw in await barcodes.read(photoPath)) {
      final gs1 = parseGs1(raw);
      final candidate = gs1?.gtin ?? raw.trim();
      // Try the GTIN as printed and as EAN-13 (GTIN-14 with a leading 0).
      for (final c in {candidate, if (candidate.length == 14 && candidate.startsWith('0')) candidate.substring(1)}) {
        final p = await products.byBarcode(c);
        if (p != null) {
          codeProduct = p.id;
          code = c;
          break;
        }
      }
      code ??= candidate;
      if (gs1 != null) reading = StripReading(batch: gs1.batch ?? '', expiry: gs1.expiry);
      if (codeProduct != null) break;
    }

    // Printed text: always read, for batch/expiry/MRP the barcode lacks.
    final page = await text.read(photoPath);
    final printed = parseStrip(page);
    reading = StripReading(
      batch: reading.batch.isNotEmpty ? reading.batch : printed.batch,
      expiry: reading.expiry ?? printed.expiry,
      mfg: printed.mfg,
      mrpPaise: printed.mrpPaise,
      unitsPerPack: printed.unitsPerPack,
      lines: printed.lines,
    );

    var suggestions = const <StripSuggestion>[];
    var confident = codeProduct != null;
    if (codeProduct == null) {
      final names = nameCandidateLines(printed.lines).map(invoiceNameTokens).where((t) => t.isNotEmpty).toList();
      final results = await matchNamesInBackground(index.entries, await voice.aliases(), names);
      final best = <int, StripSuggestion>{};
      for (final r in results) {
        for (final c in r.candidates) {
          final prev = best[c.productId];
          if (prev == null || prev.score < c.score) {
            best[c.productId] =
                StripSuggestion(c.productId, [c.entry.name, c.entry.strength].where((s) => s.isNotEmpty).join(' '), c.score);
          }
        }
        confident = confident || r.isConfident;
      }
      suggestions = (best.values.where((s) => s.score >= 0.6).toList()..sort((a, b) => b.score.compareTo(a.score)))
          .take(3)
          .toList();
      if (suggestions.length >= 2 && suggestions[0].score - suggestions[1].score < 0.1) confident = false;
    }
    AppLog.info('Strip photo: barcode=$code product=${codeProduct ?? suggestions.firstOrNull?.productId} '
        'batch=${reading.batch} exp=${reading.expiry}');
    return StripResult(
      reading: reading,
      barcode: code,
      barcodeProductId: codeProduct,
      suggestions: suggestions,
      confident: confident,
    );
  }
}
