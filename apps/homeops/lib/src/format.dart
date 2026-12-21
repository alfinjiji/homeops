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
