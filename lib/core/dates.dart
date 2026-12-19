/// Date helpers: expiry handling (MM/YY), Indian financial year, display.
library;

const _months = ['jan', 'feb', 'mar', 'apr', 'may', 'jun', 'jul', 'aug', 'sep', 'oct', 'nov', 'dec'];
const _monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

/// Last day of the month (medicines expire at the end of the printed month).
DateTime endOfMonth(int year, int month) => DateTime(year, month + 1, 0);

DateTime dateOnly(DateTime d) => DateTime(d.year, d.month, d.day);

int _year(String y) {
  final v = int.parse(y);
  return y.length <= 2 ? 2000 + v : v;
}

/// Parses expiry as printed on strips and invoices and returns the last day
/// of that month. Accepts: 03/27, 3/2027, 03-27, 03.27, 0327, MAR-27,
/// Mar 2027, 03/2027, 2027-03. Returns null when it cannot parse.
DateTime? parseExpiry(String input) {
  final s = input.trim().toLowerCase().replaceAll(RegExp(r'^(exp|expiry|exp\.?\s*date)[:.\s]*'), '');
  if (s.isEmpty) return null;
  RegExpMatch? m;
  // month name: mar-27, mar 2027, march27
  m = RegExp(r'^([a-z]{3})[a-z]*[\s\-/.,]*(\d{2}|\d{4})$').firstMatch(s);
  if (m != null) {
    final mi = _months.indexOf(m[1]!);
    if (mi < 0) return null;
    return endOfMonth(_year(m[2]!), mi + 1);
  }
  // yyyy-mm
  m = RegExp(r'^(\d{4})[\-/.](\d{1,2})$').firstMatch(s);
  if (m != null) return _valid(int.parse(m[1]!), int.parse(m[2]!));
  // mm/yy, mm/yyyy, mm-yy, mm.yy
  m = RegExp(r'^(\d{1,2})\s*[\-/.]\s*(\d{2}|\d{4})$').firstMatch(s);
  if (m != null) return _valid(_year(m[2]!), int.parse(m[1]!));
  // dd/mm/yy(yy): take the month
  m = RegExp(r'^(\d{1,2})[\-/.](\d{1,2})[\-/.](\d{2}|\d{4})$').firstMatch(s);
  if (m != null) return _valid(_year(m[3]!), int.parse(m[2]!));
  // mmyy
  m = RegExp(r'^(\d{2})(\d{2})$').firstMatch(s);
  if (m != null) return _valid(_year(m[2]!), int.parse(m[1]!));
  return null;
}

DateTime? _valid(int year, int month) {
  if (month < 1 || month > 12 || year < 2000 || year > 2100) return null;
  return endOfMonth(year, month);
}

/// "03/27"
String formatExpiry(DateTime? d) =>
    d == null ? '--/--' : '${d.month.toString().padLeft(2, '0')}/${(d.year % 100).toString().padLeft(2, '0')}';

/// Indian financial year (April-March) code, e.g. 19 Dec 2026 -> "2627".
String financialYearCode(DateTime d) {
  final start = d.month >= 4 ? d.year : d.year - 1;
  return '${(start % 100).toString().padLeft(2, '0')}${((start + 1) % 100).toString().padLeft(2, '0')}';
}

/// "19 Dec 2026"
String formatDate(DateTime d) => '${d.day} ${_monthNames[d.month - 1]} ${d.year}';

/// "19 Dec 2026, 4:05 PM"
String formatDateTime(DateTime d) {
  final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
  final ampm = d.hour < 12 ? 'AM' : 'PM';
  return '${formatDate(d)}, $h:${d.minute.toString().padLeft(2, '0')} $ampm';
}

/// Days from [today] until [expiry] (negative when expired).
int daysToExpiry(DateTime expiry, DateTime today) =>
    dateOnly(expiry).difference(dateOnly(today)).inDays;
