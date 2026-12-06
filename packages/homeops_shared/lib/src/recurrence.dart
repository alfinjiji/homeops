/// Bill recurrence: every [intervalMonths] months, on day-of-month
/// [anchorDay] (1..31, clamped to the last day of shorter months).
/// Pure date logic — dates are `DateTime` values treated as calendar dates
/// (time components are ignored), so month-end clamping is exact:
/// 31 Jan -> 28 Feb (29 in leap years) -> 31 Mar.
class Recurrence {
  final int intervalMonths;
  final int anchorDay;

  Recurrence(this.intervalMonths, this.anchorDay) {
    if (intervalMonths < 1) {
      throw ArgumentError.value(intervalMonths, 'intervalMonths', 'must be >= 1');
    }
    if (anchorDay < 1 || anchorDay > 31) {
      throw ArgumentError.value(anchorDay, 'anchorDay', 'must be 1..31');
    }
  }

  static int daysInMonth(int year, int month) =>
      DateTime.utc(year, month + 1, 0).day;

  /// The due date in [year]/[month] for this recurrence (anchor clamped).
  DateTime dueInMonth(int year, int month) {
    final dim = daysInMonth(year, month);
    final day = anchorDay > dim ? dim : anchorDay;
    return DateTime.utc(year, month, day);
  }

  /// Advance [date] by [intervalMonths] months, re-clamping to the anchor day.
  DateTime advance(DateTime date) {
    var y = date.year;
    var m = date.month + intervalMonths;
    while (m > 12) {
      m -= 12;
      y++;
    }
    return dueInMonth(y, m);
  }

  /// First due date in the month containing [from] (may be <= [from]:
  /// a bill created mid-cycle is due in the current cycle).
  DateTime firstDueOnOrAfterMonthOf(DateTime from) =>
      dueInMonth(from.year, from.month);

  /// Next due date strictly after [date]'s cycle.
  DateTime nextAfter(DateTime date) => advance(date);
}

/// Calendar-date helpers (date-only comparisons, UTC-normalised inputs).
class Dates {
  static DateTime dateOnly(DateTime d) => DateTime.utc(d.year, d.month, d.day);

  static int compareDate(DateTime a, DateTime b) =>
      dateOnly(a).compareTo(dateOnly(b));

  static bool isBeforeDate(DateTime a, DateTime b) => compareDate(a, b) < 0;
  static bool isOnOrAfterDate(DateTime a, DateTime b) => compareDate(a, b) >= 0;

  static bool isSameDate(DateTime a, DateTime b) => compareDate(a, b) == 0;

  static int daysBetween(DateTime a, DateTime b) =>
      dateOnly(b).difference(dateOnly(a)).inDays;

  static String toIsoDate(DateTime d) {
    final x = dateOnly(d);
    final m = x.month.toString().padLeft(2, '0');
    final day = x.day.toString().padLeft(2, '0');
    return '${x.year}-$m-$day';
  }

  static DateTime parseDate(String s) {
    final parts = s.split('-');
    if (parts.length != 3) throw FormatException('expected yyyy-MM-dd', s);
    return DateTime.utc(
        int.parse(parts[0]), int.parse(parts[1]), int.parse(parts[2]));
  }
}

/// Derived display status for a bill occurrence.
enum OccurrenceStatus { upcoming, dueSoon, overdue, partial, paid }

OccurrenceStatus deriveOccurrenceStatus({
  required DateTime dueDate,
  required DateTime today,
  required int? expectedCents,
  required int? paidCents,
  required DateTime? paidAt,
}) {
  if (paidAt != null) {
    if (expectedCents != null && (paidCents ?? 0) < expectedCents) {
      return OccurrenceStatus.partial;
    }
    return OccurrenceStatus.paid;
  }
  if (Dates.isBeforeDate(dueDate, today)) return OccurrenceStatus.overdue;
  if (Dates.daysBetween(today, dueDate) <= 7) return OccurrenceStatus.dueSoon;
  return OccurrenceStatus.upcoming;
}
