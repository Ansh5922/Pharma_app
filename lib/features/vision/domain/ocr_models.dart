/// Plain OCR output, independent of ML Kit, so parsing can run in an isolate
/// and be tested with hand-made layouts.
library;

class OcrWord {
  const OcrWord(this.text, this.left, this.top, this.right, this.bottom, {this.angle = 0});

  final String text;
  final double left;
  final double top;
  final double right;
  final double bottom;

  /// Text line angle in degrees (0 = level), from the recogniser.
  final double angle;

  double get cx => (left + right) / 2;
  double get cy => (top + bottom) / 2;
  double get height => bottom - top;
  double get width => right - left;

  Map<String, Object?> toJson() => {'t': text, 'l': left, 'u': top, 'r': right, 'b': bottom, 'a': angle};
  factory OcrWord.fromJson(Map<String, Object?> j) => OcrWord(
        j['t'] as String,
        (j['l'] as num).toDouble(),
        (j['u'] as num).toDouble(),
        (j['r'] as num).toDouble(),
        (j['b'] as num).toDouble(),
        angle: (j['a'] as num?)?.toDouble() ?? 0,
      );

  @override
  String toString() => 'OcrWord($text @ ${left.round()},${top.round()})';
}

/// One page: every word with its box, in image pixels.
class OcrPage {
  const OcrPage(this.words, {this.text = ''});
  final List<OcrWord> words;

  /// Full text in reading order, as the recogniser returned it.
  final String text;

  bool get isEmpty => words.isEmpty;
}
