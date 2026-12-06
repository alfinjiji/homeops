import 'package:homeops_shared/homeops_shared.dart';
import 'package:test/test.dart';

void main() {
  group('Money', () {
    test('formats minor units with grouping', () {
      expect(Money(124050, 'INR').format(), 'INR 1,240.50');
      expect(Money(79900, 'inr').format(), 'INR 799.00');
      expect(Money(-500, 'INR').format(), '-INR 5.00');
      expect(Money(0, 'USD').format(), 'USD 0.00');
    });

    test('rejects bad currency codes', () {
      expect(() => Money(1, 'IN'), throwsArgumentError);
      expect(() => Money(1, 'INRX'), throwsArgumentError);
    });

    test('arithmetic respects currency', () {
      expect((Money(100, 'INR') + Money(50, 'INR')).cents, 150);
      expect(() => Money(100, 'INR') + Money(1, 'USD'), throwsArgumentError);
    });

    test('toJson uses minor units', () {
      expect(Money(1240, 'INR').toJson(),
          {'amount_cents': 1240, 'currency': 'INR'});
    });
  });

  group('Recurrence', () {
    test('validates inputs', () {
      expect(() => Recurrence(0, 1), throwsArgumentError);
      expect(() => Recurrence(1, 0), throwsArgumentError);
      expect(() => Recurrence(1, 32), throwsArgumentError);
    });

    test('anchor 31 clamps at month end and recovers', () {
      final r = Recurrence(1, 31);
      final feb = r.dueInMonth(2026, 2);
      expect(Dates.toIsoDate(feb), '2026-02-28');
      expect(Dates.toIsoDate(r.advance(feb)), '2026-03-31');
      expect(Dates.toIsoDate(r.dueInMonth(2026, 4)), '2026-04-30');
    });

    test('leap year February has 29 days', () {
      expect(Dates.toIsoDate(Recurrence(1, 31).dueInMonth(2028, 2)), '2028-02-29');
    });

    test('quarterly and yearly intervals', () {
      expect(Dates.toIsoDate(Recurrence(3, 14).advance(DateTime.utc(2026, 11, 14))),
          '2027-02-14');
      expect(Dates.toIsoDate(Recurrence(12, 28).advance(DateTime.utc(2026, 1, 28))),
          '2027-01-28');
    });

    test('custom interval crossing year boundary', () {
      expect(Dates.toIsoDate(Recurrence(2, 5).advance(DateTime.utc(2026, 12, 5))),
          '2027-02-05');
    });
  });

  group('Dates & occurrence status', () {
    test('date-only comparisons ignore time', () {
      final a = DateTime(2026, 12, 6, 23, 59);
      final b = DateTime(2026, 12, 6, 0, 1);
      expect(Dates.isSameDate(a, b), isTrue);
      expect(Dates.daysBetween(a, DateTime(2026, 12, 9)), 3);
    });

    test('status derivation covers all states', () {
      final today = DateTime.utc(2026, 12, 6);
      OccurrenceStatus s(DateTime due, {int? exp, int? paid, DateTime? at}) =>
          deriveOccurrenceStatus(
              dueDate: due, today: today, expectedCents: exp, paidCents: paid, paidAt: at);
      expect(s(DateTime.utc(2026, 12, 20)), OccurrenceStatus.upcoming);
      expect(s(DateTime.utc(2026, 12, 10)), OccurrenceStatus.dueSoon);
      expect(s(DateTime.utc(2026, 12, 1)), OccurrenceStatus.overdue);
      expect(s(DateTime.utc(2026, 12, 20), exp: 100, paid: 100, at: today),
          OccurrenceStatus.paid);
      expect(s(DateTime.utc(2026, 12, 20), exp: 100, paid: 40, at: today),
          OccurrenceStatus.partial);
    });

    test('iso date round-trips', () {
      expect(Dates.parseDate('2026-02-28'), DateTime.utc(2026, 2, 28));
      expect(Dates.toIsoDate(DateTime(2026, 2, 8, 15)), '2026-02-08');
    });
  });
}
