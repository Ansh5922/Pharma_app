/// String similarity used by product search (and the voice matcher in M3).
library;

import 'dart:math' as math;

/// Jaro-Winkler similarity in [0, 1]. 1 = identical.
double jaroWinkler(String a, String b, {double prefixScale = 0.1}) {
  if (a == b) return a.isEmpty ? 0 : 1;
  if (a.isEmpty || b.isEmpty) return 0;
  final range = math.max(0, math.max(a.length, b.length) ~/ 2 - 1);
  final aMatch = List<bool>.filled(a.length, false);
  final bMatch = List<bool>.filled(b.length, false);
  var matches = 0;
  for (var i = 0; i < a.length; i++) {
    final lo = math.max(0, i - range);
    final hi = math.min(i + range + 1, b.length);
    for (var j = lo; j < hi; j++) {
      if (bMatch[j] || a.codeUnitAt(i) != b.codeUnitAt(j)) continue;
      aMatch[i] = true;
      bMatch[j] = true;
      matches++;
      break;
    }
  }
  if (matches == 0) return 0;
  var t = 0, k = 0;
  for (var i = 0; i < a.length; i++) {
    if (!aMatch[i]) continue;
    while (!bMatch[k]) {
      k++;
    }
    if (a.codeUnitAt(i) != b.codeUnitAt(k)) t++;
    k++;
  }
  final m = matches.toDouble();
  final jaro = (m / a.length + m / b.length + (m - t / 2) / m) / 3;
  var prefix = 0;
  final maxPrefix = math.min(4, math.min(a.length, b.length));
  while (prefix < maxPrefix && a.codeUnitAt(prefix) == b.codeUnitAt(prefix)) {
    prefix++;
  }
  return jaro + prefix * prefixScale * (1 - jaro);
}

/// Coarse sound class of the first letter so "kombiflam" can still find
/// "combiflam" while keeping fuzzy matching cheap.
String soundClass(String token) {
  if (token.isEmpty) return '';
  final c = token[0];
  if (token.startsWith('ph')) return 'f';
  const groups = {
    'c': 'k', 'k': 'k', 'q': 'k',
    's': 's', 'z': 's',
    'j': 'j', 'g': 'j',
    'v': 'v', 'w': 'v',
    'i': 'a', 'e': 'a', 'y': 'a', 'a': 'a', 'o': 'a', 'u': 'a',
    'f': 'f',
  };
  return groups[c] ?? c;
}

bool isNumeric(String token) => token.isNotEmpty && RegExp(r'^\d+(\.\d+)?$').hasMatch(token);
