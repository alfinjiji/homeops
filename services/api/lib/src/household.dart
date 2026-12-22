import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'security.dart';

class HouseholdHandler {
  final Db db;
  final AuthService auth;
  HouseholdHandler(this.db, this.auth);

  Future<Response> getHousehold(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final h = await auth.householdRow(hid);
    return jsonOk({
      'id': h['id'].toString(),
      'name': h['name'],
      'timezone': h['timezone'],
      'default_currency': h['default_currency'],
    });
  }

  Future<Response> patchHousehold(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(
        auth, user, b['household_id']?.toString(), adminOnly: true);
    final sets = <String>[];
    final params = <String, Object?>{'id': hid};
    if (b.containsKey('name')) {
      sets.add('name=@n');
      params['n'] = reqString(b, 'name');
    }
    if (b.containsKey('timezone')) {
      sets.add('timezone=@tz');
      params['tz'] = reqString(b, 'timezone');
    }
    if (b.containsKey('default_currency')) {
      final c = reqString(b, 'default_currency').toUpperCase();
      if (!RegExp(r'^[A-Z]{3}$').hasMatch(c)) {
        throw ApiException.unprocessable('default_currency must be 3 letters');
      }
      sets.add('default_currency=@cur');
      params['cur'] = c;
    }
    if (sets.isEmpty) throw ApiException.badRequest('no fields to update');
    final rows = await db.query(
        'UPDATE households SET ${sets.join(', ')} WHERE id=@id RETURNING *', params);
    await audit(db, hid, user.id, 'household', hid, 'updated');
    final h = rows.first;
    return jsonOk({
      'id': h['id'].toString(),
      'name': h['name'],
      'timezone': h['timezone'],
      'default_currency': h['default_currency'],
    });
  }

  Future<Response> listMembers(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final rows = await db.query('''
      SELECT u.*, hm.role AS role FROM household_members hm
      JOIN users u ON u.id = hm.user_id
      WHERE hm.household_id=@h ORDER BY u.display_name
    ''', {'h': hid});
    return jsonOk({
      'items': rows.map((r) => {...userPublicJson(r), 'role': r['role']}).toList()
    });
  }

  Future<Response> patchMember(
      Request req, AuthUser user, String memberUserId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(
        auth, user, b['household_id']?.toString(), adminOnly: true);
    final target = await db.queryOne(
        'SELECT role FROM household_members WHERE household_id=@h AND user_id=@u',
        {'h': hid, 'u': memberUserId});
    if (target == null) throw ApiException.notFound('member not found');
    final losesAdmin = target['role'] == 'admin' &&
        (b['role'] == 'member' || b['is_active'] == false);
    if (losesAdmin) {
      final others = await db.queryOne('''
        SELECT count(*) AS c FROM household_members hm JOIN users u ON u.id=hm.user_id
        WHERE hm.household_id=@h AND hm.role='admin' AND u.is_active AND hm.user_id<>@u
      ''', {'h': hid, 'u': memberUserId});
      if ((asInt(others?['c']) ?? 0) == 0) {
        throw ApiException.unprocessable('the household needs at least one admin');
      }
    }
    if (b.containsKey('role')) {
      final role = reqString(b, 'role');
      if (role != 'admin' && role != 'member') {
        throw ApiException.unprocessable('role must be admin or member');
      }
      await db.query(
          'UPDATE household_members SET role=@r WHERE household_id=@h AND user_id=@u',
          {'r': role, 'h': hid, 'u': memberUserId});
      await audit(db, hid, user.id, 'household_member', memberUserId, 'role_$role');
    }
    if (b.containsKey('is_active')) {
      final active = optBool(b, 'is_active', true);
      if (!active && memberUserId.toLowerCase() == user.id.toLowerCase()) {
        throw ApiException.unprocessable('you cannot deactivate yourself');
      }
      await db.query('UPDATE users SET is_active=@a WHERE id=@u',
          {'a': active, 'u': memberUserId});
      if (!active) {
        await db.query(
            'UPDATE sessions SET revoked_at=now() WHERE user_id=@u AND revoked_at IS NULL',
            {'u': memberUserId});
      }
      await audit(db, hid, user.id, 'user', memberUserId, active ? 'activated' : 'deactivated');
    }
    final row = await db.queryOne('''
      SELECT u.*, hm.role AS role FROM household_members hm
      JOIN users u ON u.id = hm.user_id
      WHERE hm.household_id=@h AND hm.user_id=@u
    ''', {'h': hid, 'u': memberUserId});
    return jsonOk({...userPublicJson(row!), 'role': row['role']});
  }

  Future<Response> createInvite(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(
        auth, user, b['household_id']?.toString(), adminOnly: true);
    final email = reqString(b, 'email');
    final role = optString(b, 'role') ?? 'member';
    if (role != 'admin' && role != 'member') {
      throw ApiException.unprocessable('role must be admin or member');
    }
    final code = await auth.createInvite(hid, email, role, user.id);
    return jsonOk({
      'code': code,
      'email': email,
      'role': role,
      'expires_in_hours': 48,
    }, status: 201);
  }

  /// Generates a 6-digit Telegram link code for the current user (10 min).
  Future<Response> telegramLinkCode(Request req, AuthUser user) async {
    final code = randomNumericCode(6);
    final exp = DateTime.now().toUtc().add(const Duration(minutes: 10));
    await db.query('''
      UPDATE users SET telegram_link_code_hash=@h, telegram_link_expires_at=@exp
      WHERE id=@u
    ''', {'h': sha256Hex(code), 'exp': exp, 'u': user.id});
    return jsonOk({
      'code': code,
      'expires_at': exp.toIso8601String(),
      'instruction': 'Send /link $code to the HomeOps Telegram bot',
    }, status: 201);
  }

  // ---- own profile (auth/self-service) ----

  Future<Response> getProfile(Request req, AuthUser user) async {
    final profile = await auth.profileOf(user.id);
    if (profile == null) throw ApiException.notFound('user not found');
    return jsonOk(profile);
  }

  Future<Response> updateProfile(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    await auth.updateDisplayName(user.id, reqString(b, 'display_name'));
    final profile = await auth.profileOf(user.id);
    return jsonOk(profile!);
  }

  Future<Response> changePassword(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    await auth.changePassword(user.id, reqString(b, 'current_password'),
        reqString(b, 'new_password'));
    return jsonOk({'ok': true, 'sessions_revoked': true});
  }

  Future<Response> changeEmail(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    await auth.changeEmail(user.id, reqString(b, 'current_password'),
        reqString(b, 'new_email'));
    return jsonOk({'ok': true, 'sessions_revoked': true});
  }

  Future<Response> dashboard(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final h = await auth.householdRow(hid);
    final tz = h['timezone'].toString();
    final now = DateTime.now().toUtc();
    final today = householdToday(tz, now);
    final in7 = today.add(const Duration(days: 7));
    final in3 = today.add(const Duration(days: 3));

    Future<int> count(String sql, Map<String, Object?> p) async {
      final r = await db.queryOne(sql, p);
      return asInt(r?['c']) ?? 0;
    }

    // Bills, not missed months: the dashboard shows one row per bill.
    final overdue = await count('''
      SELECT count(DISTINCT o.bill_id) AS c FROM bill_occurrences o JOIN bills b ON b.id=o.bill_id
      WHERE b.household_id=@h AND b.archived_at IS NULL AND b.is_active
        AND o.status<>'paid' AND o.due_date < @today
    ''', {'h': hid, 'today': today});
    final dueWeek = await count('''
      SELECT count(*) AS c FROM bill_occurrences o JOIN bills b ON b.id=o.bill_id
      WHERE b.household_id=@h AND b.archived_at IS NULL AND b.is_active
        AND o.status<>'paid' AND o.due_date >= @today AND o.due_date <= @in7
    ''', {'h': hid, 'today': today, 'in7': in7});
    final expiring = await count('''
      SELECT count(*) AS c FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL AND expiry_date IS NOT NULL
        AND expiry_date >= @today AND expiry_date <= @in3 AND quantity > 0
    ''', {'h': hid, 'today': today, 'in3': in3});
    final expired = await count('''
      SELECT count(*) AS c FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL AND expiry_date IS NOT NULL
        AND expiry_date < @today AND quantity > 0
    ''', {'h': hid, 'today': today});
    final low = await count('''
      SELECT count(*) AS c FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL
        AND low_stock_threshold IS NOT NULL AND quantity < low_stock_threshold
    ''', {'h': hid});
    final openReminders = await count('''
      SELECT count(*) AS c FROM reminders
      WHERE household_id=@h AND status='pending'
    ''', {'h': hid});

    final upcoming = await db.query('''
      SELECT o.*, b.name AS bill_name, b.currency AS bill_currency
      FROM bill_occurrences o JOIN bills b ON b.id=o.bill_id
      WHERE b.household_id=@h AND b.archived_at IS NULL AND b.is_active
        AND o.status<>'paid'
      ORDER BY o.due_date ASC LIMIT 5
    ''', {'h': hid});
    // One row per bill for the dashboard's "Due soon": the next unpaid due date
    // from today on, with whatever is already overdue folded into it. Grouping
    // happens here, before the limit, so one bill's pre-generated months can
    // never crowd out another bill. A bill that is overdue with nothing ahead
    // still gets a row. The unpaid part of a part-paid occurrence counts.
    final billsDue = await db.query('''
      SELECT b.id AS bill_id, b.name AS bill_name, b.currency AS bill_currency,
             n.id AS occurrence_id, n.due_date AS next_due,
             GREATEST(COALESCE(n.expected_amount_cents, 0) - COALESCE(n.paid_amount_cents, 0), 0) AS next_cents,
             n.expected_amount_cents IS NOT NULL AS next_known,
             COALESCE(n.carried, 0) AS next_carried,
             COALESCE(od.cnt, 0) AS overdue_count, od.since AS overdue_since,
             COALESCE(od.cents, 0) AS overdue_cents
      FROM bills b
      LEFT JOIN LATERAL (
        SELECT o.id, o.due_date, o.expected_amount_cents, o.paid_amount_cents,
               (SELECT sum(cents) FROM occurrence_carries WHERE target_id=o.id) AS carried
        FROM bill_occurrences o
        WHERE o.bill_id=b.id AND o.status<>'paid' AND o.due_date >= @today
        ORDER BY o.due_date LIMIT 1) n ON true
      LEFT JOIN LATERAL (
        SELECT count(*) AS cnt, min(due_date) AS since,
               sum(GREATEST(COALESCE(expected_amount_cents, 0) - COALESCE(paid_amount_cents, 0), 0)) AS cents
        FROM bill_occurrences
        WHERE bill_id=b.id AND status<>'paid' AND due_date < @today) od ON true
      WHERE b.household_id=@h AND b.archived_at IS NULL AND b.is_active
        AND (n.id IS NOT NULL OR COALESCE(od.cnt, 0) > 0)
      ORDER BY (COALESCE(od.cnt, 0) > 0) DESC, COALESCE(n.due_date, od.since), b.name
      LIMIT 20
    ''', {'h': hid, 'today': today});
    final recent = await db.query('''
      SELECT o.*, b.name AS bill_name, b.currency AS bill_currency
      FROM bill_occurrences o JOIN bills b ON b.id=o.bill_id
      WHERE b.household_id=@h AND o.paid_at IS NOT NULL
      ORDER BY o.paid_at DESC, o.due_date DESC LIMIT 5
    ''', {'h': hid});

    // Every active bill with when it was last paid and what is due next.
    final overview = await db.query('''
      SELECT b.id, b.name, b.currency, b.unit, c.name AS category,
             p.paid_at, p.paid_amount_cents, p.units,
             n.due_date AS next_due, n.expected_amount_cents AS next_amount
      FROM bills b
      LEFT JOIN categories c ON c.id = b.category_id
      LEFT JOIN LATERAL (
        SELECT paid_at, paid_amount_cents, units FROM bill_occurrences o
        WHERE bill_id=b.id AND paid_at IS NOT NULL
          -- not a due that was only covered by an earlier overpayment
          AND NOT EXISTS (SELECT 1 FROM occurrence_carries c
                          WHERE c.target_id=o.id AND c.cents >= o.paid_amount_cents)
        ORDER BY paid_at DESC, due_date DESC LIMIT 1) p ON true
      LEFT JOIN LATERAL (
        SELECT due_date, expected_amount_cents FROM bill_occurrences
        WHERE bill_id=b.id AND status<>'paid' ORDER BY due_date LIMIT 1) n ON true
      WHERE b.household_id=@h AND b.archived_at IS NULL AND b.is_active
      ORDER BY b.name LIMIT 30
    ''', {'h': hid});

    Map<String, Object?> occWithBill(Map<String, Object?> r) => {
          ...occurrenceJson(r, today),
          'bill_name': r['bill_name'],
          'currency': r['bill_currency'],
        };

    return jsonOk({
      'household_id': hid,
      'timezone': tz,
      'today': isoDate(today),
      'counts': {
        'overdue_bills': overdue,
        'due_this_week': dueWeek,
        'expiring_soon': expiring,
        'expired_items': expired,
        'low_stock_items': low,
        'open_reminders': openReminders,
      },
      'bills_overview': [
        for (final r in overview)
          {
            'bill_id': r['id'].toString(),
            'name': r['name'],
            'category': r['category'],
            'currency': r['currency'],
            'unit': r['unit'],
            'last_paid_at': asDate(r['paid_at']) == null ? null : isoDate(asDate(r['paid_at'])),
            'last_paid_cents': asInt(r['paid_amount_cents']),
            'last_units': asDouble(r['units']),
            'next_due': asDate(r['next_due']) == null ? null : isoDate(asDate(r['next_due'])),
            'next_amount_cents': asInt(r['next_amount']),
          }
      ],
      'upcoming_bills': upcoming.map(occWithBill).toList(),
      'bills_due': [
        for (final r in billsDue)
          {
            'bill_id': r['bill_id'].toString(),
            'bill_name': r['bill_name'],
            'currency': r['bill_currency'],
            'occurrence_id': r['occurrence_id']?.toString(),
            'next_due': asDate(r['next_due']) == null ? null : isoDate(asDate(r['next_due'])),
            'next_cents': r['occurrence_id'] == null || r['next_known'] != true
                ? null
                : asInt(r['next_cents']),
            // Already paid on this due from an earlier overpayment.
            'next_carried_cents': asInt(r['next_carried']) ?? 0,
            'overdue_count': asInt(r['overdue_count']) ?? 0,
            'overdue_since':
                asDate(r['overdue_since']) == null ? null : isoDate(asDate(r['overdue_since'])),
            'overdue_cents': asInt(r['overdue_cents']) ?? 0,
          }
      ],
      'recent_payments': recent.map(occWithBill).toList(),
    });
  }
}
