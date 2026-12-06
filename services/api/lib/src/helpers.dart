import 'dart:convert';

import 'package:homeops_shared/homeops_shared.dart';
import 'package:shelf/shelf.dart';

import 'config.dart';
import 'errors.dart';

Response jsonOk(Object? body, {int status = 200}) => Response(
      status,
      headers: {'content-type': 'application/json'},
      body: jsonEncode(body),
    );

Response problem(ApiException e) => Response(
      e.status,
      headers: {'content-type': 'application/json'},
      body: e.encode(),
    );

Future<Map<String, Object?>> readJsonBody(Request req) async {
  final text = await req.readAsString();
  if (text.trim().isEmpty) return {};
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (_) {
    throw ApiException.badRequest('request body must be valid JSON');
  }
  if (decoded is! Map) throw ApiException.badRequest('request body must be a JSON object');
  return decoded.map((k, v) => MapEntry(k.toString(), v as Object?));
}

String reqString(Map<String, Object?> b, String key, {bool required = true, String? def}) {
  final v = b[key];
  if (v == null) {
    if (required) throw ApiException.unprocessable('$key is required', {key: 'required'});
    return def ?? '';
  }
  if (v is! String || v.isEmpty) {
    throw ApiException.unprocessable('$key must be a non-empty string', {key: 'invalid'});
  }
  return v;
}

String? optString(Map<String, Object?> b, String key) {
  final v = b[key];
  if (v == null) return null;
  if (v is! String) throw ApiException.unprocessable('$key must be a string', {key: 'invalid'});
  return v.isEmpty ? null : v;
}

int reqInt(Map<String, Object?> b, String key, {int? min, int? max}) {
  final v = b[key];
  if (v is! int) throw ApiException.unprocessable('$key must be an integer', {key: 'invalid'});
  if ((min != null && v < min) || (max != null && v > max)) {
    throw ApiException.unprocessable('$key out of range', {key: 'range'});
  }
  return v;
}

int? optInt(Map<String, Object?> b, String key) {
  final v = b[key];
  if (v == null) return null;
  if (v is! int) throw ApiException.unprocessable('$key must be an integer', {key: 'invalid'});
  return v;
}

bool optBool(Map<String, Object?> b, String key, bool def) {
  final v = b[key];
  if (v == null) return def;
  if (v is! bool) throw ApiException.unprocessable('$key must be a boolean', {key: 'invalid'});
  return v;
}

/// Cursor pagination: cursor is base64url(offset). Response shape per §5.
class Page {
  final int limit;
  final int offset;
  Page(this.limit, this.offset);

  factory Page.fromRequest(Request req) {
    final q = req.url.queryParameters;
    final limit = (int.tryParse(q['limit'] ?? '') ?? 50).clamp(1, 200);
    var offset = 0;
    final cursor = q['cursor'];
    if (cursor != null && cursor.isNotEmpty) {
      try {
        final padded = cursor + '=' * ((4 - cursor.length % 4) % 4);
        offset = int.parse(utf8.decode(base64Url.decode(padded)));
      } catch (_) {
        throw ApiException.badRequest('invalid cursor');
      }
    }
    return Page(limit, offset);
  }

  Map<String, Object?> envelope(List<Object?> items, int totalFetched) {
    final nextOffset = offset + items.length;
    final hasMore = totalFetched > items.length; // caller fetches limit+1
    final trimmed = hasMore ? items.sublist(0, limit) : items;
    return {
      'items': trimmed,
      'next_cursor': hasMore
          ? base64Url.encode(utf8.encode('$nextOffset')).replaceAll('=', '')
          : null,
    };
  }
}

// ---------------------------------------------------------------------------
// DB value conversion (postgres returns DateTime/int/String/num variants)
// ---------------------------------------------------------------------------

int? asInt(Object? v) {
  if (v == null) return null;
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v);
  return null;
}

double? asDouble(Object? v) {
  if (v == null) return null;
  if (v is num) return v.toDouble();
  if (v is String) return double.tryParse(v);
  return null;
}

DateTime? asDateTime(Object? v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  if (v is String) return DateTime.tryParse(v);
  return null;
}

/// Calendar date (yyyy-MM-dd) normalisation for `date` columns.
DateTime? asDate(Object? v) {
  final d = asDateTime(v);
  return d == null ? null : Dates.dateOnly(d);
}

String isoDate(DateTime? d) => d == null ? '' : Dates.toIsoDate(d);

DateTime parseBodyDate(Object? v, String key) {
  if (v is! String) {
    throw ApiException.unprocessable('$key must be a yyyy-MM-dd date', {key: 'invalid'});
  }
  try {
    return Dates.parseDate(v);
  } catch (_) {
    throw ApiException.unprocessable('$key must be a yyyy-MM-dd date', {key: 'invalid'});
  }
}

/// Household-local "today" for a timezone name (see config.tzOffsetFor).
DateTime householdToday(String zone, DateTime nowUtc) {
  final local = nowUtc.toUtc().add(tzOffsetFor(zone));
  return Dates.dateOnly(local);
}

List<String> asStringList(Object? v) {
  if (v is List) return v.map((e) => e.toString()).toList();
  if (v is String) {
    // postgres may render arrays as {a,b}
    final t = v.replaceAll(RegExp(r'^\{|\}$'), '');
    if (t.isEmpty) return const [];
    return t.split(',').map((s) => s.replaceAll('"', '')).toList();
  }
  return const [];
}

List<int> asIntList(Object? v) =>
    asStringList(v).map((s) => int.tryParse(s) ?? 0).toList();

String? moneyCurrency(Map<String, Object?> row, String prefix, String fallback) {
  return (row['${prefix}currency'] as String?) ?? fallback;
}

Map<String, Object?>? moneyJson(int? cents, String currency) =>
    cents == null ? null : Money(cents, currency).toJson();
