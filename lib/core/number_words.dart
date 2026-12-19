/// Amount in words using the Indian system (thousand, lakh, crore),
/// as printed on invoices: "Rupees One Thousand Two Hundred Five and Fifty Paise Only".
library;

const _ones = [
  '', 'One', 'Two', 'Three', 'Four', 'Five', 'Six', 'Seven', 'Eight', 'Nine', 'Ten',
  'Eleven', 'Twelve', 'Thirteen', 'Fourteen', 'Fifteen', 'Sixteen', 'Seventeen',
  'Eighteen', 'Nineteen',
];
const _tens = ['', '', 'Twenty', 'Thirty', 'Forty', 'Fifty', 'Sixty', 'Seventy', 'Eighty', 'Ninety'];

String _belowHundred(int n) {
  if (n < 20) return _ones[n];
  final t = _tens[n ~/ 10];
  return n % 10 == 0 ? t : '$t ${_ones[n % 10]}';
}

String _belowThousand(int n) {
  final h = n ~/ 100, r = n % 100;
  final parts = <String>[];
  if (h > 0) parts.add('${_ones[h]} Hundred');
  if (r > 0) parts.add(_belowHundred(r));
  return parts.join(' ');
}

/// Whole number in Indian words. 0 -> "Zero".
String numberToIndianWords(int n) {
  if (n == 0) return 'Zero';
  if (n < 0) return 'Minus ${numberToIndianWords(-n)}';
  final parts = <String>[];
  final crore = n ~/ 10000000;
  n %= 10000000;
  final lakh = n ~/ 100000;
  n %= 100000;
  final thousand = n ~/ 1000;
  n %= 1000;
  if (crore > 0) parts.add('${numberToIndianWords(crore)} Crore');
  if (lakh > 0) parts.add('${_belowHundred(lakh)} Lakh');
  if (thousand > 0) parts.add('${_belowHundred(thousand)} Thousand');
  if (n > 0) parts.add(_belowThousand(n));
  return parts.join(' ');
}

String rupeesInWords(int paise) {
  final neg = paise < 0;
  final abs = paise.abs();
  final r = abs ~/ 100, p = abs % 100;
  final b = StringBuffer(neg ? 'Minus Rupees ' : 'Rupees ')..write(numberToIndianWords(r));
  if (p > 0) b.write(' and ${_belowHundred(p)} Paise');
  b.write(' Only');
  return b.toString();
}
