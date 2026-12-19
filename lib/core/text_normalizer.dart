/// Shared text normalisation for search, aliases and the voice matcher.
/// Lower-case, strip punctuation, collapse whitespace, split digits from letters
/// ("dolo650" -> "dolo 650", "500mg" -> "500 mg").
String normalizeText(String input) {
  var s = input.toLowerCase();
  s = s.replaceAll(RegExp(r'[^a-z0-9\u0900-\u097f.\s]'), ' ');
  // Keep decimal points ("2.5"), drop every other dot ("tab." -> "tab").
  s = s.replaceAll(RegExp(r'(?<=\d)\.(?=\d)'), '\u0000');
  s = s.replaceAll('.', ' ').replaceAll('\u0000', '.');
  s = s.replaceAllMapped(RegExp(r'([a-z])(\d)'), (m) => '${m[1]} ${m[2]}');
  s = s.replaceAllMapped(RegExp(r'(\d)([a-z])'), (m) => '${m[1]} ${m[2]}');
  return s.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Name used for prefix search: normalised name + strength.
String productSearchKey(String name, String strength) =>
    normalizeText('$name $strength');
