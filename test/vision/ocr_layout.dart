import 'dart:math' as math;

import 'package:chemist_voice/features/vision/domain/ocr_models.dart';

/// Builds an OCR page like ML Kit returns: one box per word.
/// [rows]: (y, [(x, cell text)]); a cell's words are laid out left to right.
/// [tiltDeg] rotates the page clockwise (a photo taken at an angle).
OcrPage layout(List<(double, List<(double, String)>)> rows, {double charW = 8, double h = 14, double tiltDeg = 0}) {
  final a = tiltDeg * math.pi / 180;
  final words = <OcrWord>[];
  for (final (y, cells) in rows) {
    for (final (x0, text) in cells) {
      var x = x0;
      for (final w in text.split(' ').where((w) => w.isNotEmpty)) {
        final width = w.length * charW;
        // rotate the word's centre, keep the box size
        final cx = x + width / 2, cy = y + h / 2;
        final rx = cx * math.cos(a) - cy * math.sin(a);
        final ry = cx * math.sin(a) + cy * math.cos(a);
        words.add(OcrWord(w, rx - width / 2, ry - h / 2, rx + width / 2, ry + h / 2, angle: tiltDeg));
        x += width + charW * 0.6;
      }
    }
  }
  words.shuffle(math.Random(3)); // the recogniser's order is not reading order
  return OcrPage(words, text: words.map((w) => w.text).join(' '));
}

/// Same, but one title row is drawn larger.
OcrPage withTitle(String title, OcrPage page) => OcrPage([
      ...() {
        var x = 20.0;
        final out = <OcrWord>[];
        for (final w in title.split(' ')) {
          out.add(OcrWord(w, x, 0, x + w.length * 14, 24));
          x += w.length * 14 + 10;
        }
        return out;
      }(),
      ...page.words,
    ]);
