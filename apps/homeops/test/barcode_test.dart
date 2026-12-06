import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/barcode_screen.dart';

void main() {
  group('isValidBarcode', () {
    test('accepts EAN/UPC and stock labels, rejects junk', () {
      expect(isValidBarcode('8901234567890'), isTrue);
      expect(isValidBarcode('012345678905'), isTrue);
      expect(isValidBarcode('  8901234567890  '), isTrue);
      expect(isValidBarcode('MILK-1L'), isTrue);
      expect(isValidBarcode(''), isFalse);
      expect(isValidBarcode('   '), isFalse);
      expect(isValidBarcode('ab'), isFalse);
      expect(isValidBarcode('has spaces in it'), isFalse);
      expect(isValidBarcode('x' * 129), isFalse);
    });
  });
}
