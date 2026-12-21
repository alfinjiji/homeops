import 'package:homeops_shared/homeops_shared.dart';
import 'package:intl/intl.dart';

const _symbols = {
  'INR': '₹',
  'USD': '\$',
  'EUR': '€',
  'GBP': '£',
  'AED': 'د.إ',
};

/// ₹1,240.00 style formatting from minor units (never float math on amounts;
/// intl renders the integer cents value).
String formatMoney(int? cents, String currency) {
  if (cents == null) return '—';
  final symbol = _symbols[currency.toUpperCase()] ?? currency.toUpperCase();
  final fmt = NumberFormat.currency(
    locale: 'en_IN',
    symbol: symbol,
    decimalDigits: 2,
  );
  return fmt.format(cents / 100);
}

String formatQty(double v) {
  if (v == v.roundToDouble()) return v.toInt().toString();
  return v.toStringAsFixed(2).replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
}

final _dateFmt = DateFormat('d MMM yyyy');
final _shortFmt = DateFormat('d MMM');

String formatDate(DateTime? d) => d == null ? '—' : _dateFmt.format(d);
String formatShortDate(DateTime? d) => d == null ? '—' : _shortFmt.format(d);

/// Relative due label: 'today', 'tomorrow', 'Fri', 'in 5 days', '2d late'.
String dueLabel(DateTime due, DateTime today) {
  final diff = Dates.daysBetween(today, due);
  if (diff < 0) return diff == -1 ? '1d late' : '${-diff}d late';
  if (diff == 0) return 'today';
  if (diff == 1) return 'tomorrow';
  if (diff <= 7) return DateFormat('EEE').format(due);
  if (diff <= 30) return 'in $diff days';
  return formatShortDate(due);
}

DateTime? parseDateOnly(Object? v) {
  if (v is! String || v.isEmpty) return null;
  try {
    return Dates.parseDate(v);
  } catch (_) {
    return DateTime.tryParse(v);
  }
}

DateTime? parseDateTime(Object? v) {
  if (v is! String || v.isEmpty) return null;
  return DateTime.tryParse(v)?.toLocal();
}

String isoDate(DateTime d) => Dates.toIsoDate(d);

/// A usage amount in the unit that reads naturally: 340 MB rather than
/// 0.34 GB, 450 Wh rather than 0.45 kWh.
String formatAmount(double v, String unit) {
  var value = v;
  var u = unit;
  if (u == 'GB') {
    // The server counts in decimal gigabytes.
    if (value > 0 && value < 0.001) {
      value *= 1e6;
      u = 'KB';
    } else if (value > 0 && value < 1) {
      value *= 1000;
      u = 'MB';
    } else if (value >= 1000) {
      value /= 1000;
      u = 'TB';
    }
  } else if (u == 'kWh' && value > 0 && value < 1) {
    value *= 1000;
    u = 'Wh';
  }
  var s = value >= 100
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(value >= 10 ? 1 : 2);
  if (s.contains('.')) {
    s = s.replaceAll(RegExp(r'0+$'), '').replaceAll(RegExp(r'\.$'), '');
  }
  return u.isEmpty ? s : '$s $u';
}

/// "just now", "12 s ago", "5 min ago", "3 h ago".
String agoLabel(DateTime then, DateTime now) {
  final s = now.difference(then).inSeconds;
  if (s < 5) return 'just now';
  if (s < 60) return '$s s ago';
  if (s < 3600) return '${s ~/ 60} min ago';
  if (s < 86400) return '${s ~/ 3600} h ago';
  return formatDate(then);
}

/// How long a machine has been up: "3 d 4 h", "7 h 12 min", "9 min".
String formatUptime(int seconds) {
  final d = seconds ~/ 86400, h = seconds % 86400 ~/ 3600, m = seconds % 3600 ~/ 60;
  if (d > 0) return '$d d $h h';
  if (h > 0) return '$h h $m min';
  return '$m min';
}

/// Human size: 1.2 GB, 340 MB, 12 KB.
String formatBytes(int bytes) {
  const units = ['B', 'KB', 'MB', 'GB', 'TB'];
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  return i == 0 ? '$bytes B' : '${v.toStringAsFixed(v >= 100 ? 0 : 1)} ${units[i]}';
}

/// Heading for a day of photos: 'Today', 'Yesterday', 'Monday', '12 Nov',
/// '3 Feb 2025'.
String dayLabel(DateTime day, DateTime now) {
  final diff = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(day.year, day.month, day.day))
      .inDays;
  if (diff == 0) return 'Today';
  if (diff == 1) return 'Yesterday';
  if (diff > 1 && diff < 7) return DateFormat('EEEE').format(day);
  if (day.year == now.year) return DateFormat('d MMMM').format(day);
  return DateFormat('d MMMM yyyy').format(day);
}

String formatTime(DateTime d) => DateFormat('h:mm a').format(d);
