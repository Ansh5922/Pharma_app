import 'package:chemist_voice/core/money.dart';
import 'package:chemist_voice/core/text_normalizer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('divRound rounds half away from zero', () {
    expect(divRound(5, 2), 3);
    expect(divRound(4, 3), 1);
    expect(divRound(-5, 2), -3);
    expect(divRound(10, 4), 3);
  });

  test('priceForQty: 7 tablets of a Rs 32.50 strip of 15', () {
    // 3250 * 7 / 15 = 1516.67 -> 1517 paise
    expect(priceForQty(pricePaise: 3250, pricePackUnits: 15, qtyBase: 7), 1517);
    expect(priceForQty(pricePaise: 3250, pricePackUnits: 15, qtyBase: 15), 3250);
  });

  test('parseRupees', () {
    expect(parseRupees('32.5'), 3250);
    expect(parseRupees('₹1,234.56'), 123456);
    expect(parseRupees('Rs. 10'), 1000);
    expect(parseRupees('12.345'), 1234);
    expect(parseRupees('abc'), isNull);
  });

  test('formatRupees uses Indian grouping', () {
    expect(formatRupees(123456789), '₹12,34,567.89');
    expect(formatRupees(5), '₹0.05');
    expect(formatRupees(-150000), '-₹1,500.00');
  });

  test('normalizeText', () {
    expect(normalizeText('Dolo650'), 'dolo 650');
    expect(normalizeText('Pan-D  Tab.'), 'pan d tab');
    expect(normalizeText('Calcirol 2.5mg'), 'calcirol 2.5 mg');
  });
}
