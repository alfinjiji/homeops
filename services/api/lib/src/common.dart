import 'dart:convert';

import 'package:homeops_shared/homeops_shared.dart';

import 'auth_service.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

/// Resolves the household for a request: explicit id (must be a membership)
/// or the user's default (first) household. [adminOnly] enforces role.
Future<String> resolveHousehold(AuthService auth, AuthUser user,
    String? explicit, {bool adminOnly = false}) async {
  final hid = explicit ?? await auth.defaultHouseholdId(user.id);
  final role = await auth.memberRole(hid, user.id);
  if (role == null) throw ApiException.forbidden('not a member of this household');
  if (adminOnly && role != 'admin') {
    throw ApiException.forbidden('admin role required');
  }
  return hid;
}

Future<void> audit(Db db, String householdId, String actorId, String entity,
    String entityId, String action,
    [Map<String, Object?> payload = const {}]) async {
  await db.query('''
    INSERT INTO audit_events(household_id, actor_id, entity, entity_id, action, payload)
    VALUES (@h,@a,@e,@eid,@act,@p::jsonb)
  ''', {
    'h': householdId,
    'a': actorId,
    'e': entity,
    'eid': entityId,
    'act': action,
    'p': jsonEncode(payload),
  });
}

// ---------------------------------------------------------------------------
// Bill occurrence generation (shared by Bills handler + reminder worker)
// ---------------------------------------------------------------------------

typedef QueryFn = Future<List<Map<String, Object?>>> Function(String,
    [Map<String, Object?>]);

/// Ensures occurrences exist from the current cycle up to [horizonMonths]
/// ahead. Idempotent via UNIQUE(bill_id, due_date) + ON CONFLICT DO NOTHING.
Future<void> ensureOccurrences(
  QueryFn q,
  Map<String, Object?> bill,
  DateTime today, {
  int horizonMonths = 18,
}) async {
  final recurrence =
      Recurrence(asInt(bill['interval_months']) ?? 1, asInt(bill['anchor_day']) ?? 1);
  final agg = await q(
      'SELECT max(due_date) AS max_due, min(due_date) AS min_due FROM bill_occurrences WHERE bill_id = @b',
      {'b': bill['id'].toString()});
  final maxDue = agg.isEmpty ? null : asDate(agg.first['max_due']);
  DateTime start;
  DateTime? prev;
  if (maxDue != null) {
    start = recurrence.advance(maxDue);
    prev = maxDue;
  } else {
    start = recurrence.firstDueOnOrAfterMonthOf(today);
    prev = null;
  }
  final horizon = DateTime.utc(today.year, today.month + horizonMonths + 1, 1);
  var due = start;
  var guard = 0;
  while (due.isBefore(horizon) && guard++ < 240) {
    await q('''
      INSERT INTO bill_occurrences(bill_id, period_start, period_end, due_date, expected_amount_cents, status)
      VALUES (@b, @ps, @pe, @due, @exp, 'upcoming')
      ON CONFLICT (bill_id, due_date) DO NOTHING
    ''', {
      'b': bill['id'].toString(),
      'ps': prev,
      'pe': due,
      'due': due,
      'exp': asInt(bill['expected_amount_cents']),
    });
    prev = due;
    due = recurrence.advance(due);
  }
}

Map<String, Object?> occurrenceJson(Map<String, Object?> r, DateTime today) {
  final due = asDate(r['due_date']) ?? today;
  final exp = asInt(r['expected_amount_cents']);
  final paid = asInt(r['paid_amount_cents']);
  final paidAt = asDate(r['paid_at']);
  final status = deriveOccurrenceStatus(
          dueDate: due, today: today, expectedCents: exp, paidCents: paid, paidAt: paidAt)
      .name;
  return {
    'id': r['id'].toString(),
    'bill_id': r['bill_id'].toString(),
    'period_start': asDate(r['period_start']) == null ? null : isoDate(asDate(r['period_start'])),
    'period_end': asDate(r['period_end']) == null ? null : isoDate(asDate(r['period_end'])),
    'due_date': isoDate(due),
    'expected_amount_cents': exp,
    'paid_amount_cents': paid,
    'paid_at': paidAt == null ? null : isoDate(paidAt),
    'status': r['status'],
    'display_status': status,
    'payment_method': r['payment_method'],
    'reference': r['reference'],
    'paid_by': r['paid_by']?.toString(),
    'note': r['note'],
    'units': asDouble(r['units']),
  };
}
