import 'package:homeops_shared/homeops_shared.dart';
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

class BillsHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  BillsHandler(this.db, this.config, this.auth);

  Future<DateTime> _today(String householdId) async {
    final h = await auth.householdRow(householdId);
    return householdToday(h['timezone'].toString(), DateTime.now().toUtc());
  }

  Future<Map<String, Object?>> _bill(String id, String householdId) async {
    final r = await db.queryOne(
        'SELECT * FROM bills WHERE id=@id AND household_id=@h AND archived_at IS NULL',
        {'id': id, 'h': householdId});
    if (r == null) throw ApiException.notFound('bill not found');
    return r;
  }

  Future<Map<String, Object?>?> _lastPaid(String billId) => db.queryOne('''
    SELECT * FROM bill_occurrences
    WHERE bill_id=@b AND paid_at IS NOT NULL
    ORDER BY paid_at DESC, due_date DESC LIMIT 1
  ''', {'b': billId});

  Future<Map<String, Object?>?> _nextOccurrence(String billId) => db.queryOne('''
    SELECT * FROM bill_occurrences
    WHERE bill_id=@b AND status <> 'paid'
    ORDER BY due_date ASC LIMIT 1
  ''', {'b': billId});

  Future<Map<String, Object?>> billJson(
      Map<String, Object?> r, DateTime today,
      {bool detail = false}) async {
    final last = await _lastPaid(r['id'].toString());
    final next = await _nextOccurrence(r['id'].toString());
    final out = <String, Object?>{
      'id': r['id'].toString(),
      'household_id': r['household_id'].toString(),
      'category_id': r['category_id']?.toString(),
      'name': r['name'],
      'provider': r['provider'],
      'account_ref_masked': r['account_ref_masked'],
      'interval_months': asInt(r['interval_months']),
      'anchor_day': asInt(r['anchor_day']),
      'expected_amount_cents': asInt(r['expected_amount_cents']),
      'currency': r['currency'],
      'reminder_lead_days': asIntList(r['reminder_lead_days']),
      'payment_method_default': r['payment_method_default'],
      'notes': r['notes'],
      'is_active': r['is_active'] == true,
      'last_paid': last == null
          ? null
          : {
              'paid_at': isoDate(asDate(last['paid_at'])),
              'paid_amount_cents': asInt(last['paid_amount_cents']),
              'currency': r['currency'],
              'due_date': isoDate(asDate(last['due_date'])),
              'payment_method': last['payment_method'],
              'paid_by': last['paid_by']?.toString(),
            },
      'next_occurrence':
          next == null ? null : occurrenceJson(next, today),
    };
    if (detail) {
      final hist = await db.query('''
        SELECT * FROM bill_occurrences WHERE bill_id=@b
        ORDER BY due_date DESC LIMIT 50
      ''', {'b': r['id'].toString()});
      out['history'] = hist.map((h) => occurrenceJson(h, today)).toList();
    }
    return out;
  }

  Future<Response> list(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    final page = Page.fromRequest(req);
    final rows = await db.query('''
      SELECT * FROM bills
      WHERE household_id=@h AND archived_at IS NULL
      ORDER BY name LIMIT @lim OFFSET @off
    ''', {'h': hid, 'lim': page.limit + 1, 'off': page.offset});
    final items = <Object?>[];
    for (final r in rows) {
      items.add(await billJson(r, today));
    }
    return jsonOk(page.envelope(items, rows.length));
  }

  List<int> _leadDays(Map<String, Object?> b) {
    final v = b['reminder_lead_days'];
    if (v == null) return const [7, 1, 0];
    if (v is! List) {
      throw ApiException.unprocessable('reminder_lead_days must be an array');
    }
    final out = <int>{};
    for (final e in v) {
      if (e is! int || e < 0 || e > 60) {
        throw ApiException.unprocessable('reminder_lead_days values must be 0..60');
      }
      out.add(e);
    }
    return out.toList()..sort((a, b) => b.compareTo(a));
  }

  String _currency(Map<String, Object?> b, String fallback) {
    final c = (b['currency'] as String?)?.toUpperCase() ?? fallback;
    if (!RegExp(r'^[A-Z]{3}$').hasMatch(c)) {
      throw ApiException.unprocessable('currency must be a 3-letter code');
    }
    return c;
  }

  Future<void> _checkCategory(String? catId, String hid) async {
    if (catId == null) return;
    final r = await db.queryOne(
        'SELECT id FROM categories WHERE id=@id AND household_id=@h AND kind=@k',
        {'id': catId, 'h': hid, 'k': 'bill'});
    if (r == null) throw ApiException.unprocessable('unknown bill category');
  }

  Future<Response> create(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final h = await auth.householdRow(hid);
    final today = householdToday(h['timezone'].toString(), DateTime.now().toUtc());
    final name = reqString(b, 'name');
    final interval = reqInt(b, 'interval_months', min: 1, max: 120);
    final anchor = reqInt(b, 'anchor_day', min: 1, max: 31);
    final expected = optInt(b, 'expected_amount_cents');
    if (expected != null && expected < 0) {
      throw ApiException.unprocessable('expected_amount_cents must be >= 0');
    }
    final currency = _currency(b, h['default_currency'].toString());
    final catId = optString(b, 'category_id');
    await _checkCategory(catId, hid);
    final leads = _leadDays(b);
    final row = await db.queryOne('''
      INSERT INTO bills(household_id, category_id, name, provider, account_ref_masked,
        interval_months, anchor_day, expected_amount_cents, currency,
        reminder_lead_days, payment_method_default, notes)
      VALUES (@h,@cat,@name,@prov,@acct,@inv,@anchor,@exp,@cur,@leads,@method,@notes)
      RETURNING *
    ''', {
      'h': hid, 'cat': catId, 'name': name, 'prov': optString(b, 'provider'),
      'acct': optString(b, 'account_ref_masked'), 'inv': interval, 'anchor': anchor,
      'exp': expected, 'cur': currency, 'leads': leads,
      'method': optString(b, 'payment_method_default'), 'notes': optString(b, 'notes'),
    });
    if (row == null) throw ApiException.internal('bill insert failed');
    await ensureOccurrences(db.query, row, today);
    return jsonOk(await billJson(row, today, detail: true), status: 201);
  }

  Future<Response> getOne(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    final r = await _bill(id, hid);
    await ensureOccurrences(db.query, r, today);
    return jsonOk(await billJson(r, today, detail: true));
  }

  Future<Response> patch(Request req, AuthUser user, String id) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    final r = await _bill(id, hid);
    final sets = <String>{};
    final params = <String, Object?>{'id': id};
    void setField(String col, Object? val, String param) {
      sets.add('$col=@$param');
      params[param] = val;
    }

    if (b.containsKey('name')) setField('name', reqString(b, 'name'), 'name');
    if (b.containsKey('provider')) setField('provider', optString(b, 'provider'), 'prov');
    if (b.containsKey('notes')) setField('notes', optString(b, 'notes'), 'notes');
    if (b.containsKey('payment_method_default')) {
      setField('payment_method_default', optString(b, 'payment_method_default'), 'method');
    }
    if (b.containsKey('is_active')) {
      setField('is_active', optBool(b, 'is_active', true), 'active');
    }
    int? newInterval, newAnchor;
    if (b.containsKey('interval_months')) {
      newInterval = reqInt(b, 'interval_months', min: 1, max: 120);
      setField('interval_months', newInterval, 'inv');
    }
    if (b.containsKey('anchor_day')) {
      newAnchor = reqInt(b, 'anchor_day', min: 1, max: 31);
      setField('anchor_day', newAnchor, 'anchor');
    }
    if (b.containsKey('expected_amount_cents')) {
      setField('expected_amount_cents', optInt(b, 'expected_amount_cents'), 'exp');
    }
    if (b.containsKey('currency')) {
      final h = await auth.householdRow(hid);
      setField('currency', _currency(b, h['default_currency'].toString()), 'cur');
    }
    if (b.containsKey('reminder_lead_days')) {
      setField('reminder_lead_days', _leadDays(b), 'leads');
    }
    if (b.containsKey('category_id')) {
      final cat = optString(b, 'category_id');
      await _checkCategory(cat, hid);
      setField('category_id', cat, 'cat');
    }
    if (sets.isEmpty) throw ApiException.badRequest('no fields to update');

    var updated = r;
    await db.transaction<void>((tx) async {
      final rows = await tx.query(
          'UPDATE bills SET ${sets.join(', ')} WHERE id=@id RETURNING *', params);
      updated = rows.first;
      if (newInterval != null || newAnchor != null) {
        // Regenerate only *future unpaid* occurrences; paid/current untouched.
        await tx.execute('''
          DELETE FROM bill_occurrences
          WHERE bill_id=@b AND paid_at IS NULL AND due_date > @today
        ''', {'b': id, 'today': today});
        await ensureOccurrences(tx.query, updated, today);
      }
    });
    await audit(db, hid, user.id, 'bill', id, 'updated');
    return jsonOk(await billJson(updated, today, detail: true));
  }

  Future<Response> archive(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id'], adminOnly: true);
    await _bill(id, hid);
    await db.query(
        'UPDATE bills SET archived_at=now(), is_active=false WHERE id=@id', {'id': id});
    await audit(db, hid, user.id, 'bill', id, 'archived');
    return jsonOk({'id': id, 'archived': true});
  }

  Future<Response> occurrences(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    await _bill(id, hid);
    final page = Page.fromRequest(req);
    final rows = await db.query('''
      SELECT * FROM bill_occurrences WHERE bill_id=@b
      ORDER BY due_date DESC LIMIT @lim OFFSET @off
    ''', {'b': id, 'lim': page.limit + 1, 'off': page.offset});
    return jsonOk(page.envelope(
        rows.map((r) => occurrenceJson(r, today)).toList(), rows.length));
  }

  Future<Response> pay(Request req, AuthUser user, String billId, String occId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    final bill = await _bill(billId, hid);
    final occ = await db.queryOne(
        'SELECT * FROM bill_occurrences WHERE id=@id AND bill_id=@b',
        {'id': occId, 'b': billId});
    if (occ == null) throw ApiException.notFound('occurrence not found');
    final amount = reqInt(b, 'paid_amount_cents', min: 0);
    if (amount <= 0) throw ApiException.unprocessable('paid_amount_cents must be > 0');
    final paidDate = b['paid_at'] == null
        ? today
        : parseBodyDate(b['paid_at'], 'paid_at');
    if (occ['status'] == 'paid') {
      throw ApiException.conflict('occurrence already paid');
    }
    final already = asInt(occ['paid_amount_cents']) ?? 0;
    final total = already + amount;
    final expected = asInt(occ['expected_amount_cents']) ?? asInt(bill['expected_amount_cents']);
    final newStatus =
        (expected != null && total < expected) ? 'partial' : 'paid';
    late Map<String, Object?> updated;
    await db.transaction<void>((tx) async {
      final rows = await tx.query('''
        UPDATE bill_occurrences
        SET paid_amount_cents=@amt, paid_at=@date, status=@st,
            payment_method=COALESCE(@method, payment_method),
            reference=COALESCE(@ref, reference),
            note=COALESCE(@note, note), paid_by=@by
        WHERE id=@id RETURNING *
      ''', {
        'amt': total,
        'date': paidDate,
        'st': newStatus,
        'method': optString(b, 'payment_method'),
        'ref': optString(b, 'reference'),
        'note': optString(b, 'note'),
        'by': user.id,
        'id': occId,
      });
      updated = rows.first;
      if (newStatus == 'paid') {
        final due = asDate(updated['due_date'])!;
        final rec = Recurrence(asInt(bill['interval_months']) ?? 1,
            asInt(bill['anchor_day']) ?? 1);
        final nextDue = rec.advance(due);
        await tx.execute('''
          INSERT INTO bill_occurrences(bill_id, period_start, period_end, due_date, expected_amount_cents, status)
          VALUES (@b,@ps,@pe,@due,@exp,'upcoming')
          ON CONFLICT (bill_id, due_date) DO NOTHING
        ''', {
          'b': billId,
          'ps': due,
          'pe': nextDue,
          'due': nextDue,
          'exp': expected,
        });
      }
    });
    await audit(db, hid, user.id, 'bill_occurrence', occId, 'paid', {
      'amount_cents': amount,
      'total_cents': total,
      'status': newStatus,
    });
    return jsonOk(occurrenceJson(updated, today));
  }

  Future<Response> categories(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final kind = req.url.queryParameters['kind'];
    final rows = await db.query('''
      SELECT id, kind, name, icon, sort_order FROM categories
      WHERE household_id=@h AND (@kind::text IS NULL OR kind=@kind::text)
      ORDER BY kind, sort_order, name
    ''', {'h': hid, 'kind': kind});
    return jsonOk({
      'items': rows
          .map((r) => {
                'id': r['id'].toString(),
                'kind': r['kind'],
                'name': r['name'],
                'icon': r['icon'],
                'sort_order': asInt(r['sort_order']),
              })
          .toList()
    });
  }

  Future<Response> exportCsv(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final rows = await db.query('''
      SELECT b.name AS bill_name, b.provider, o.due_date, o.paid_at,
             o.paid_amount_cents, o.expected_amount_cents, b.currency,
             o.payment_method, o.reference,
             u.display_name AS paid_by_name
      FROM bill_occurrences o
      JOIN bills b ON b.id = o.bill_id
      LEFT JOIN users u ON u.id = o.paid_by
      WHERE b.household_id=@h AND o.paid_at IS NOT NULL
      ORDER BY o.paid_at DESC
    ''', {'h': hid});
    String esc(Object? v) {
      final s = '${v ?? ''}';
      return s.contains(',') || s.contains('"') || s.contains('\n')
          ? '"${s.replaceAll('"', '""')}"'
          : s;
    }

    final buf = StringBuffer(
        'bill,provider,due_date,paid_at,paid_amount_cents,expected_amount_cents,currency,payment_method,reference,paid_by\n');
    for (final r in rows) {
      buf.writeln([
        esc(r['bill_name']), esc(r['provider']), isoDate(asDate(r['due_date'])),
        isoDate(asDate(r['paid_at'])), asInt(r['paid_amount_cents']) ?? '',
        asInt(r['expected_amount_cents']) ?? '', esc(r['currency']),
        esc(r['payment_method']), esc(r['reference']), esc(r['paid_by_name']),
      ].join(','));
    }
    return Response(200, headers: {
      'content-type': 'text/csv; charset=utf-8',
      'content-disposition': 'attachment; filename="bill-payments.csv"',
    }, body: buf.toString());
  }
}
