/// Money helpers. All amounts are integer paise; never use double for money.
library;

/// Rounds a/b to the nearest integer, half away from zero.
int divRound(int a, int b) {
  if (b == 0) throw ArgumentError('division by zero');
  final neg = (a < 0) != (b < 0);
  final q = (a.abs() * 2 + b.abs()) ~/ (b.abs() * 2);
  return neg ? -q : q;
}

/// Price of [qtyBase] base units when [pricePaise] is the price of
/// [pricePackUnits] base units. Rounded to the nearest paisa.
int priceForQty({required int pricePaise, required int pricePackUnits, required int qtyBase}) =>
    divRound(pricePaise * qtyBase, pricePackUnits);

/// Parses "32.5", "32.50", "₹1,234.5" into paise. Returns null if invalid.
int? parseRupees(String input) {
  final s = input.replaceAll(RegExp(r'[₹,\s]|Rs\.?', caseSensitive: false), '');
  final m = RegExp(r'^(-?)(\d+)(?:\.(\d{0,2})\d*)?$').firstMatch(s);
  if (m == null) return null;
  final rupees = int.parse(m.group(2)!);
  final frac = (m.group(3) ?? '').padRight(2, '0');
  final paise = rupees * 100 + int.parse(frac);
  return m.group(1) == '-' ? -paise : paise;
}

/// Formats paise as "₹1,234.50" with Indian digit grouping.
String formatRupees(int paise, {bool symbol = true}) {
  final neg = paise < 0;
  final abs = paise.abs();
  final rupees = (abs ~/ 100).toString();
  final p = (abs % 100).toString().padLeft(2, '0');
  String grouped;
  if (rupees.length <= 3) {
    grouped = rupees;
  } else {
    final last3 = rupees.substring(rupees.length - 3);
    var head = rupees.substring(0, rupees.length - 3);
    final parts = <String>[];
    while (head.length > 2) {
      parts.insert(0, head.substring(head.length - 2));
      head = head.substring(0, head.length - 2);
    }
    if (head.isNotEmpty) parts.insert(0, head);
    grouped = '${parts.join(',')},$last3';
  }
  return '${neg ? '-' : ''}${symbol ? '₹' : ''}$grouped.$p';
}

/// Basis points as a percent label: 500 -> "5%", 750 -> "7.5%", 1250 -> "12.5%".
String formatPercentBp(int bp) {
  final whole = bp ~/ 100, frac = bp % 100;
  if (frac == 0) return '$whole%';
  final f = frac.toString().padLeft(2, '0').replaceAll(RegExp(r'0$'), '');
  return '$whole.$f%';
}
