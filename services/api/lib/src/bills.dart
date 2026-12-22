import 'dart:convert';
import 'dart:io';

import 'package:homeops_shared/homeops_shared.dart';
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'storage.dart';
import 'security.dart';

/// Phone photos of a paper bill are a few megabytes.
const maxReceiptBytes = 10 * 1000 * 1000;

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
      'unit': r['unit'],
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
              'units': asDouble(last['units']),
              'paid_by': last['paid_by']?.toString(),
            },
      'next_occurrence':
          next == null ? null : occurrenceJson(next, today),
    };
    if (detail) {
      // History is what has happened plus the next one due; the rest of the
      // generated future schedule would bury it.
      final hist = await db.query('''
        SELECT * FROM bill_occurrences
        WHERE bill_id=@b AND (paid_at IS NOT NULL OR due_date <= @today
          OR id = (SELECT id FROM bill_occurrences
                   WHERE bill_id=@b AND status<>'paid' AND due_date > @today
                   ORDER BY due_date LIMIT 1))
        ORDER BY due_date DESC LIMIT 50
      ''', {'b': r['id'].toString(), 'today': today});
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

  /// The unit printed on the bill (kWh, kL, …), when usage is tracked.
  String? _unit(Map<String, Object?> b) {
    final u = optString(b, 'unit')?.trim();
    if (u != null && u.length > 12) {
      throw ApiException.unprocessable('unit is too long', {'unit': 'too_long'});
    }
    return (u == null || u.isEmpty) ? null : u;
  }

  double? _units(Map<String, Object?> b) {
    final v = optNum(b, 'units');
    if (v != null && v < 0) {
      throw ApiException.unprocessable('units must be >= 0', {'units': 'invalid'});
    }
    return v;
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
    final c = optString(b, 'currency')?.toUpperCase() ?? fallback;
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
    var catId = optString(b, 'category_id');
    await _checkCategory(catId, hid);
    // The presets name a category instead of knowing its id.
    final catName = optString(b, 'category');
    if (catId == null && catName != null) {
      catId = (await db.queryOne(
              "SELECT id FROM categories WHERE household_id=@h AND kind='bill' AND lower(name)=lower(@n)",
              {'h': hid, 'n': catName}))?['id']
          ?.toString();
    }
    final leads = _leadDays(b);
    final row = await db.queryOne('''
      INSERT INTO bills(household_id, category_id, name, provider, account_ref_masked,
        interval_months, anchor_day, expected_amount_cents, currency,
        reminder_lead_days, payment_method_default, notes, unit)
      VALUES (@h,@cat,@name,@prov,@acct,@inv,@anchor,@exp,@cur,@leads,@method,@notes,@unit)
      RETURNING *
    ''', {
      'h': hid, 'cat': catId, 'name': name, 'prov': optString(b, 'provider'),
      'acct': optString(b, 'account_ref_masked'), 'inv': interval, 'anchor': anchor,
      'exp': expected, 'cur': currency, 'leads': leads,
      'method': optString(b, 'payment_method_default'), 'notes': optString(b, 'notes'),
      'unit': _unit(b),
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
    if (b.containsKey('unit')) setField('unit', _unit(b), 'unit');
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
    final amountChanged = b.containsKey('expected_amount_cents');
    if (amountChanged) {
      final expected = optInt(b, 'expected_amount_cents');
      if (expected != null && expected < 0) {
        throw ApiException.unprocessable('expected_amount_cents must be >= 0');
      }
      setField('expected_amount_cents', expected, 'exp');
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
      if (amountChanged) {
        await tx.execute('''
          UPDATE bill_occurrences SET expected_amount_cents=@exp
          WHERE bill_id=@b AND status='upcoming'
        ''', {'b': id, 'exp': asInt(updated['expected_amount_cents'])});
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
    await db.query(
        "UPDATE reminders SET status='done', completed_at=now() WHERE bill_id=@id AND status<>'done'",
        {'id': id});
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
    final amount = reqInt(b, 'paid_amount_cents', min: 0);
    if (amount <= 0) throw ApiException.unprocessable('paid_amount_cents must be > 0');
    final paidDate = b['paid_at'] == null
        ? today
        : parseBodyDate(b['paid_at'], 'paid_at');
    final carry = b['carry_forward'] == true;
    var total = 0, excess = 0, stored = 0;
    var newStatus = 'paid';
    int? expected;
    var carried = <Map<String, Object?>>[];
    late Map<String, Object?> updated;
    await db.transaction<void>((tx) async {
      final occ = await tx.queryOne(
          'SELECT * FROM bill_occurrences WHERE id=@id AND bill_id=@b FOR UPDATE',
          {'id': occId, 'b': billId});
      if (occ == null) throw ApiException.notFound('occurrence not found');
      if (occ['status'] == 'paid') {
        throw ApiException.conflict('occurrence already paid');
      }
      total = (asInt(occ['paid_amount_cents']) ?? 0) + amount;
      expected = asInt(occ['expected_amount_cents']) ??
          asInt(bill['expected_amount_cents']);
      // With the box ticked, what is paid beyond this due goes to the next ones.
      excess = carry && expected != null && total > expected! ? total - expected! : 0;
      stored = total - excess;
      newStatus =
          (expected != null && stored < expected!) ? 'partial' : 'paid';
      final rows = await tx.query('''
        UPDATE bill_occurrences
        SET paid_amount_cents=@amt, paid_at=@date, status=@st,
            payment_method=COALESCE(@method, payment_method),
            reference=COALESCE(@ref, reference),
            note=COALESCE(@note, note), units=COALESCE(@units, units), paid_by=@by
        WHERE id=@id RETURNING *
      ''', {
        'amt': stored,
        'date': paidDate,
        'st': newStatus,
        'method': optString(b, 'payment_method'),
        'ref': optString(b, 'reference'),
        'note': optString(b, 'note'),
        'units': _units(b),
        'by': user.id,
        'id': occId,
      });
      updated = rows.first;
      if (newStatus == 'paid') {
        await tx.execute('''
          UPDATE reminders SET status='done', completed_by=@by, completed_at=now()
          WHERE bill_occurrence_id=@o AND status<>'done'
        ''', {'o': occId, 'by': user.id});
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
        if (excess > 0) {
          carried = await _carryForward(tx, billId, bill, occId, rec, due, excess, paidDate, user.id);
        }
      }
    });
    await audit(db, hid, user.id, 'bill_occurrence', occId, 'paid', {
      'amount_cents': amount,
      'total_cents': total,
      'status': newStatus,
      if (carried.isNotEmpty) 'carried_cents': carried.fold<int>(0, (a, c) => a + (c['cents'] as int)),
    });
    return jsonOk({...occurrenceJson(updated, today), 'carried_forward': carried});
  }

  /// Puts [excess] cents, paid beyond one due, onto the dues after it, oldest
  /// first: each takes what it still owes and the rest moves on. Each part is
  /// recorded so that undoing the payment can take it back. Stops when the
  /// money is used up or a due has no known amount.
  Future<List<Map<String, Object?>>> _carryForward(
      Tx tx,
      String billId,
      Map<String, Object?> bill,
      String sourceId,
      Recurrence rec,
      DateTime fromDue,
      int excess,
      DateTime paidDate,
      String by) async {
    final applied = <Map<String, Object?>>[];
    var left = excess;
    var cursor = fromDue;
    for (var i = 0; i < 24 && left > 0; i++) {
      cursor = rec.advance(cursor);
      await tx.execute('''
        INSERT INTO bill_occurrences(bill_id, period_start, period_end, due_date, expected_amount_cents, status)
        VALUES (@b,@ps,@pe,@due,@exp,'upcoming')
        ON CONFLICT (bill_id, due_date) DO NOTHING
      ''', {
        'b': billId,
        'ps': cursor,
        'pe': cursor,
        'due': cursor,
        'exp': asInt(bill['expected_amount_cents']),
      });
      final occ = await tx.queryOne(
          'SELECT * FROM bill_occurrences WHERE bill_id=@b AND due_date=@d FOR UPDATE',
          {'b': billId, 'd': cursor});
      if (occ == null || occ['status'] == 'paid') continue;
      final exp = asInt(occ['expected_amount_cents']) ?? asInt(bill['expected_amount_cents']);
      if (exp == null) break;
      final had = asInt(occ['paid_amount_cents']) ?? 0;
      final owed = exp - had;
      if (owed <= 0) continue;
      final take = left < owed ? left : owed;
      final status = had + take >= exp ? 'paid' : 'partial';
      final id = occ['id'].toString();
      await tx.execute('''
        UPDATE bill_occurrences SET paid_amount_cents=@amt, paid_at=@date, status=@st, paid_by=@by
        WHERE id=@id
      ''', {'amt': had + take, 'date': paidDate, 'st': status, 'by': by, 'id': id});
      await tx.execute('''
        INSERT INTO occurrence_carries(source_id, target_id, cents) VALUES (@s::uuid, @t::uuid, @c)
        ON CONFLICT (source_id, target_id) DO UPDATE SET cents = occurrence_carries.cents + @c
      ''', {'s': sourceId, 't': id, 'c': take});
      if (status == 'paid') {
        await tx.execute('''
          UPDATE reminders SET status='done', completed_by=@by, completed_at=now()
          WHERE bill_occurrence_id=@o AND status<>'done'
        ''', {'o': id, 'by': by});
      }
      applied.add({'due_date': isoDate(cursor), 'cents': take, 'status': status});
      left -= take;
    }
    return applied;
  }

  /// Takes back what [sourceId]'s overpayment put on later dues.
  Future<void> _undoCarries(Tx tx, String sourceId) async {
    final rows = await tx.query('''
      SELECT c.target_id, c.cents, o.paid_amount_cents, o.expected_amount_cents, o.manual
      FROM occurrence_carries c JOIN bill_occurrences o ON o.id = c.target_id
      WHERE c.source_id=@s::uuid
    ''', {'s': sourceId});
    for (final r in rows) {
      final left = (asInt(r['paid_amount_cents']) ?? 0) - (asInt(r['cents']) ?? 0);
      final id = r['target_id'].toString();
      if (left <= 0) {
        await tx.execute('''
          UPDATE bill_occurrences SET paid_amount_cents=NULL, paid_at=NULL, status='upcoming',
            payment_method=NULL, reference=NULL, note=NULL, units=NULL, paid_by=NULL
          WHERE id=@id::uuid
        ''', {'id': id});
      } else {
        await tx.execute(
            "UPDATE bill_occurrences SET paid_amount_cents=@a, status='partial' WHERE id=@id::uuid",
            {'a': left, 'id': id});
      }
    }
    await tx.execute('DELETE FROM occurrence_carries WHERE source_id=@s::uuid', {'s': sourceId});
  }

  /// POST /bills/{id}/payments — a payment made earlier, including before the
  /// bill was added here. It settles that month's scheduled entry if there is
  /// one, and otherwise adds its own history row.
  Future<Response> recordPayment(Request req, AuthUser user, String billId) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final today = await _today(hid);
    final bill = await _bill(billId, hid);
    final amount = reqInt(b, 'paid_amount_cents', min: 1);
    final paidDate = parseBodyDate(b['paid_at'], 'paid_at');
    if (paidDate.isAfter(today)) {
      throw ApiException.unprocessable('paid_at cannot be in the future', {'paid_at': 'future'});
    }
    final values = <String, Object?>{
      'b': billId,
      'amt': amount,
      'date': paidDate,
      'method': optString(b, 'payment_method'),
      'ref': optString(b, 'reference'),
      'note': optString(b, 'note'),
      'units': _units(b),
      'by': user.id,
    };
    final anchor = asInt(bill['anchor_day']) ?? 1;
    final lastDay = DateTime.utc(paidDate.year, paidDate.month + 1, 0).day;
    final due = DateTime.utc(paidDate.year, paidDate.month, anchor < lastDay ? anchor : lastDay);
    late Map<String, Object?> row;
    await db.transaction<void>((tx) async {
      final occ = await tx.queryOne(
          'SELECT id, status FROM bill_occurrences WHERE bill_id=@b AND due_date=@d FOR UPDATE',
          {'b': billId, 'd': due});
      if (occ != null && occ['status'] == 'upcoming') {
        row = (await tx.queryOne('''
          UPDATE bill_occurrences SET paid_amount_cents=@amt, paid_at=@date, status='paid',
            payment_method=@method, reference=@ref, note=@note, units=@units, paid_by=@by
          WHERE id=@id RETURNING *
        ''', {...values..remove('b'), 'id': occ['id'].toString()}))!;
        await tx.execute('''
          UPDATE reminders SET status='done', completed_by=@by, completed_at=now()
          WHERE bill_occurrence_id=@o AND status<>'done'
        ''', {'o': occ['id'].toString(), 'by': user.id});
        return;
      }
      // Two payments in one month: file the second under its own date.
      final rows = await tx.query('''
        INSERT INTO bill_occurrences(bill_id, due_date, paid_amount_cents, paid_at, status,
          payment_method, reference, note, units, paid_by, manual)
        VALUES (@b,@due,@amt,@date,'paid',@method,@ref,@note,@units,@by,true)
        ON CONFLICT (bill_id, due_date) DO NOTHING RETURNING *
      ''', {...values, 'due': occ == null ? due : paidDate});
      if (rows.isEmpty) {
        throw ApiException.conflict('a payment is already recorded on that date');
      }
      row = rows.first;
    });
    await audit(db, hid, user.id, 'bill_occurrence', row['id'].toString(), 'recorded', {
      'amount_cents': amount,
    });
    return jsonOk(occurrenceJson(row, today), status: 201);
  }

  /// DELETE /bills/{id}/occurrences/{occ}/payment — undoes a mistaken entry.
  Future<Response> removePayment(Request req, AuthUser user, String billId, String occId) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final occ = await _occurrenceOf(billId, occId, hid);
    if (occ['paid_at'] == null) throw ApiException.conflict('nothing was paid here');
    if (occ['paid_by']?.toString() != user.id &&
        await auth.memberRole(hid, user.id) != 'admin') {
      throw ApiException.forbidden('only the person who paid or an admin can undo this');
    }
    // What this payment carried onto later dues goes back off them first.
    await db.transaction<void>((tx) async {
      await _undoCarries(tx, occId);
      // Money that was carried here is no longer tracked once this is undone.
      await tx.execute('DELETE FROM occurrence_carries WHERE target_id=@t::uuid', {'t': occId});
    });
    if (occ['manual'] == true) {
      final files = await db.query(
          'SELECT storage_path FROM receipt_files WHERE bill_occurrence_id=@o', {'o': occId});
      if (files.isNotEmpty) StoragePool(config).requireWritable();
      await db.query('DELETE FROM bill_occurrences WHERE id=@id', {'id': occId});
      for (final f in files) {
        try {
          await File('${config.receiptsDir}/${f['storage_path']}').delete();
        } catch (_) {}
      }
    } else {
      await db.query('''
        UPDATE bill_occurrences SET paid_amount_cents=NULL, paid_at=NULL, status='upcoming',
          payment_method=NULL, reference=NULL, note=NULL, units=NULL, paid_by=NULL
        WHERE id=@id
      ''', {'id': occId});
    }
    await audit(db, hid, user.id, 'bill_occurrence', occId, 'payment_removed', {
      'amount_cents': asInt(occ['paid_amount_cents']),
    });
    return jsonOk({'ok': true});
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

  // ---- trends (3.3) ----

  Future<Response> trends(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final today = await _today(hid);
    final monthsWanted =
        (int.tryParse(req.url.queryParameters['months'] ?? '') ?? 12)
            .clamp(1, 24);
    final billId = req.url.queryParameters['bill_id'];
    if (billId != null) await _bill(billId, hid);
    final rows = billId == null
        ? await db.query('''
            SELECT to_char(date_trunc('month', o.paid_at), 'YYYY-MM') AS month,
                   o.paid_amount_cents AS amount_cents, o.units
            FROM bill_occurrences o JOIN bills b ON b.id = o.bill_id
            WHERE b.household_id=@h AND b.archived_at IS NULL AND o.paid_at IS NOT NULL
          ''', {'h': hid})
        : await db.query('''
            SELECT to_char(date_trunc('month', o.paid_at), 'YYYY-MM') AS month,
                   o.paid_amount_cents AS amount_cents, o.units
            FROM bill_occurrences o JOIN bills b ON b.id = o.bill_id
            WHERE b.household_id=@h AND b.id=@bid AND o.paid_at IS NOT NULL
          ''', {'h': hid, 'bid': billId});
    final totals = <String, int>{};
    final counts = <String, int>{};
    final units = <String, double>{};
    for (final r in rows) {
      final month = r['month'].toString();
      totals[month] = (totals[month] ?? 0) + (asInt(r['amount_cents']) ?? 0);
      counts[month] = (counts[month] ?? 0) + 1;
      final u = asDouble(r['units']);
      if (u != null) units[month] = (units[month] ?? 0) + u;
    }
    final months = <Object?>[];
    var y = today.year, m = today.month;
    final keys = <String>[];
    for (var i = 0; i < monthsWanted; i++) {
      keys.add('${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}');
      m--;
      if (m == 0) {
        m = 12;
        y--;
      }
    }
    for (final k in keys.reversed) {
      months.add({
        'month': k,
        'units': units[k],
        'total_cents': totals[k] ?? 0,
        'count': counts[k] ?? 0,
      });
    }
    return jsonOk({'months': months, if (billId != null) 'bill_id': billId});
  }

  // ---- receipts (3.3) ----

  Future<Map<String, Object?>> _occurrenceOf(
      String billId, String occId, String hid) async {
    await _bill(billId, hid);
    final occ = await db.queryOne(
        'SELECT * FROM bill_occurrences WHERE id=@id AND bill_id=@b',
        {'id': occId, 'b': billId});
    if (occ == null) throw ApiException.notFound('occurrence not found');
    return occ;
  }

  Map<String, Object?> receiptJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'bill_occurrence_id': r['bill_occurrence_id'].toString(),
        'filename': r['filename'],
        'content_type': r['content_type'],
        'size_bytes': asInt(r['size_bytes']),
        'uploaded_by': r['uploaded_by'].toString(),
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
        'download_url': '/receipts/${r['id']}/content',
      };

  bool _magicOk(String contentType, List<int> b) {
    bool starts(List<int> sig, [int offset = 0]) {
      if (b.length < offset + sig.length) return false;
      for (var i = 0; i < sig.length; i++) {
        if (b[offset + i] != sig[i]) return false;
      }
      return true;
    }

    return switch (contentType) {
      'image/png' => starts([137, 80, 78, 71]),
      'image/jpeg' => starts([255, 216, 255]),
      'application/pdf' => starts([37, 80, 68, 70]),
      'image/webp' => starts([82, 73, 70, 70]) && starts([87, 69, 66, 80], 8),
      _ => false,
    };
  }

  Future<Response> uploadReceipt(
      Request req, AuthUser user, String billId, String occId) async {
    final b = await readJsonBody(req, maxBytes: maxReceiptBytes * 4 ~/ 3 + 4096);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    await _occurrenceOf(billId, occId, hid);
    final filenameRaw = reqString(b, 'filename');
    final contentType = reqString(b, 'content_type').toLowerCase();
    const allowed = {'image/png', 'image/jpeg', 'image/webp', 'application/pdf'};
    if (!allowed.contains(contentType)) {
      throw ApiException.unprocessable('unsupported content_type', {
        'content_type': 'must be png/jpeg/webp/pdf'
      });
    }
    final b64 = reqString(b, 'content_base64');
    List<int> bytes;
    try {
      bytes = base64Decode(b64);
    } catch (_) {
      throw ApiException.unprocessable('content_base64 is not valid base64');
    }
    if (bytes.isEmpty) throw ApiException.unprocessable('empty file');
    if (bytes.length > maxReceiptBytes) {
      throw ApiException.unprocessable('file too large (max 10 MB)', {
        'size_bytes': '${bytes.length}'
      });
    }
    if (!_magicOk(contentType, bytes)) {
      throw ApiException.unprocessable('file content does not match content_type');
    }
    final baseName = filenameRaw.split(RegExp(r'[/\\]')).last;
    final safe = baseName.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    final stamp = DateTime.now().microsecondsSinceEpoch;
    final storedName =
        '$stamp-${randomToken(6).replaceAll(RegExp(r'[^A-Za-z0-9]'), '')}-${safe.isEmpty || safe == '.' || safe == '..' ? 'receipt' : safe}';
    final relPath = '$hid/$occId/$storedName';
    StoragePool(config).requireWritable();
    final file = File('${config.receiptsDir}/$relPath');
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
    try {
      final row = await db.queryOne('''
        INSERT INTO receipt_files(bill_occurrence_id, filename, content_type, size_bytes, storage_path, uploaded_by)
        VALUES (@occ,@fn,@ct,@sz,@path,@by) RETURNING *
      ''', {
        'occ': occId, 'fn': safe, 'ct': contentType, 'sz': bytes.length,
        'path': relPath, 'by': user.id,
      });
      await audit(db, hid, user.id, 'receipt', row!['id'].toString(), 'uploaded', {
        'occurrence_id': occId,
        'content_type': contentType,
        'size_bytes': bytes.length,
      });
      return jsonOk(receiptJson(row), status: 201);
    } catch (e) {
      try {
        await file.delete();
      } catch (_) {}
      rethrow;
    }
  }

  Future<Response> listReceipts(
      Request req, AuthUser user, String billId, String occId) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _occurrenceOf(billId, occId, hid);
    final rows = await db.query('''
      SELECT * FROM receipt_files WHERE bill_occurrence_id=@o ORDER BY created_at DESC
    ''', {'o': occId});
    return jsonOk({'items': rows.map(receiptJson).toList()});
  }

  Future<Map<String, Object?>> _receiptForUser(String receiptId, AuthUser user) async {
    final r = await db.queryOne('''
      SELECT rf.*, b.household_id AS household_id
      FROM receipt_files rf
      JOIN bill_occurrences o ON o.id = rf.bill_occurrence_id
      JOIN bills b ON b.id = o.bill_id
      WHERE rf.id=@id
    ''', {'id': receiptId});
    if (r == null) throw ApiException.notFound('receipt not found');
    final role = await auth.memberRole(r['household_id'].toString(), user.id);
    if (role == null) throw ApiException.notFound('receipt not found');
    return r;
  }

  Future<Response> receiptContent(AuthUser user, String receiptId) async {
    final r = await _receiptForUser(receiptId, user);
    final file = File('${config.receiptsDir}/${r['storage_path']}');
    if (!await file.exists()) throw ApiException.notFound('receipt file missing');
    final bytes = await file.readAsBytes();
    return Response(200, headers: {
      'content-type': r['content_type'].toString(),
      'content-disposition': 'inline; filename="${r['filename']}"',
    }, body: bytes);
  }

  Future<Response> deleteReceipt(AuthUser user, String receiptId) async {
    final r = await _receiptForUser(receiptId, user);
    final role = await auth.memberRole(r['household_id'].toString(), user.id);
    if (r['uploaded_by'].toString() != user.id && role != 'admin') {
      throw ApiException.forbidden('only the uploader or an admin can delete this receipt');
    }
    await db.query('DELETE FROM receipt_files WHERE id=@id', {'id': receiptId});
    try {
      await File('${config.receiptsDir}/${r['storage_path']}').delete();
    } catch (_) {}
    return jsonOk({'id': receiptId, 'deleted': true});
  }

  Future<Response> exportCsv(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final rows = await db.query('''
      SELECT b.name AS bill_name, b.provider, o.due_date, o.paid_at, o.units, b.unit,
             o.paid_amount_cents, o.expected_amount_cents, b.currency,
             o.payment_method, o.reference,
             u.display_name AS paid_by_name
      FROM bill_occurrences o
      JOIN bills b ON b.id = o.bill_id
      LEFT JOIN users u ON u.id = o.paid_by
      WHERE b.household_id=@h AND o.paid_at IS NOT NULL
      ORDER BY o.paid_at DESC
    ''', {'h': hid});
    const esc = csvCell;

    final buf = StringBuffer(
        'bill,provider,due_date,paid_at,paid_amount_cents,expected_amount_cents,currency,payment_method,reference,paid_by,units,unit\n');
    for (final r in rows) {
      buf.writeln([
        esc(r['bill_name']), esc(r['provider']), isoDate(asDate(r['due_date'])),
        isoDate(asDate(r['paid_at'])), asInt(r['paid_amount_cents']) ?? '',
        asInt(r['expected_amount_cents']) ?? '', esc(r['currency']),
        esc(r['payment_method']), esc(r['reference']), esc(r['paid_by_name']),
        asDouble(r['units']) ?? '', esc(r['unit']),
      ].join(','));
    }
    return Response(200, headers: {
      'content-type': 'text/csv; charset=utf-8',
      'content-disposition': 'attachment; filename="bill-payments.csv"',
    }, body: buf.toString());
  }
}
