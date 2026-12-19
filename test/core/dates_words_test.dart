import 'package:chemist_voice/core/dates.dart';
import 'package:chemist_voice/core/number_words.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('parseExpiry returns the last day of the month', () {
    final cases = {
      '03/27': DateTime(2027, 3, 31),
      '3/2027': DateTime(2027, 3, 31),
      '03-27': DateTime(2027, 3, 31),
      '02.28': DateTime(2028, 2, 29),
      '0327': DateTime(2027, 3, 31),
      'MAR-27': DateTime(2027, 3, 31),
      'Mar 2027': DateTime(2027, 3, 31),
      'march27': DateTime(2027, 3, 31),
      '2027-11': DateTime(2027, 11, 30),
      'Exp: 12/26': DateTime(2026, 12, 31),
      '15/06/2027': DateTime(2027, 6, 30),
    };
    cases.forEach((input, expected) {
      test(input, () => expect(parseExpiry(input), expected));
    });

    test('invalid input', () {
      for (final bad in ['', '13/27', 'abc', '00/27', 'foo-27', '1']) {
        expect(parseExpiry(bad), isNull, reason: bad);
      }
    });
  });

  test('formatExpiry', () {
    expect(formatExpiry(DateTime(2027, 3, 31)), '03/27');
    expect(formatExpiry(null), '--/--');
  });

  test('financial year code (April-March)', () {
    expect(financialYearCode(DateTime(2026, 12, 19)), '2627');
    expect(financialYearCode(DateTime(2027, 3, 31)), '2627');
    expect(financialYearCode(DateTime(2027, 4, 1)), '2728');
    expect(financialYearCode(DateTime(2099, 5, 1)), '9900');
  });

  test('formatDateTime', () {
    expect(formatDateTime(DateTime(2026, 12, 19, 16, 5)), '19 Dec 2026, 4:05 PM');
    expect(formatDateTime(DateTime(2026, 1, 2, 0, 0)), '2 Jan 2026, 12:00 AM');
  });

  group('amount in words (Indian system)', () {
    test('numbers', () {
      expect(numberToIndianWords(0), 'Zero');
      expect(numberToIndianWords(15), 'Fifteen');
      expect(numberToIndianWords(105), 'One Hundred Five');
      expect(numberToIndianWords(1205), 'One Thousand Two Hundred Five');
      expect(numberToIndianWords(250000), 'Two Lakh Fifty Thousand');
      expect(numberToIndianWords(12345678), 'One Crore Twenty Three Lakh Forty Five Thousand Six Hundred Seventy Eight');
    });

    test('rupees and paise', () {
      expect(rupeesInWords(150000), 'Rupees One Thousand Five Hundred Only');
      expect(rupeesInWords(1550), 'Rupees Fifteen and Fifty Paise Only');
      expect(rupeesInWords(0), 'Rupees Zero Only');
    });
  });
}
