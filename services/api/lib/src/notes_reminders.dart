import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

class NotesRemindersHandler {
  final Db db;
  final AuthService auth;
  NotesRemindersHandler(this.db, this.auth);

  // ---------------- Notes ----------------

  Map<String, Object?> noteJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'household_id': r['household_id'].toString(),
        'title': r['title'],
        'body': r['body'],
        'pinned': r['pinned'] == true,
        'tags': asStringList(r['tags']),
        'author_id': r['author_id'].toString(),
        'last_editor_id': r['last_editor_id'].toString(),
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
        'updated_at': asDateTime(r['updated_at'])?.toIso8601String(),
      };

  Future<Map<String, Object?>> _note(String id, String hid) async {
    final r = await db.queryOne(
        'SELECT * FROM notes WHERE id=@id AND household_id=@h AND archived_at IS NULL',
        {'id': id, 'h': hid});
    if (r == null) throw ApiException.notFound('note not found');
    return r;
  }

  List<String> _tags(Map<String, Object?> b) {
    final v = b['tags'];
    if (v == null) return const [];
    if (v is! List) throw ApiException.unprocessable('tags must be an array of strings');
    return v.map((e) {
      if (e is! String) throw ApiException.unprocessable('tags must be strings');
      return e;
    }).toList();
  }

  Future<Response> listNotes(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final page = Page.fromRequest(req);
    final q = (req.url.queryParameters['search'] ?? '').trim();
    final qp = '%${q.replaceAll('%', r'\%').replaceAll('_', r'\_')}%';
    final rows = await db.query('''
      SELECT * FROM notes
      WHERE household_id=@h AND archived_at IS NULL
        AND (@q='' OR title ILIKE @qp OR body ILIKE @qp)
      ORDER BY pinned DESC, updated_at DESC
      LIMIT @lim OFFSET @off
    ''', {'h': hid, 'q': q, 'qp': qp, 'lim': page.limit + 1, 'off': page.offset});
    return jsonOk(page.envelope(rows.map(noteJson).toList(), rows.length));
  }

  Future<Response> createNote(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final row = await db.queryOne('''
      INSERT INTO notes(household_id, title, body, pinned, tags, author_id, last_editor_id)
      VALUES (@h,@t,@body,@pin,@tags,@a,@a) RETURNING *
    ''', {
      'h': hid, 't': reqString(b, 'title'), 'body': optString(b, 'body') ?? '',
      'pin': optBool(b, 'pinned', false), 'tags': _tags(b), 'a': user.id,
    });
    return jsonOk(noteJson(row!), status: 201);
  }

  Future<Response> getNote(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    return jsonOk(noteJson(await _note(id, hid)));
  }

  Future<Response> patchNote(Request req, AuthUser user, String id) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    await _note(id, hid);
    final sets = <String>[];
    final params = <String, Object?>{'id': id, 'editor': user.id};
    if (b.containsKey('title')) {
      sets.add('title=@t');
      params['t'] = reqString(b, 'title');
    }
    if (b.containsKey('body')) {
      sets.add('body=@body');
      params['body'] = b['body'] is String ? b['body'] : '';
    }
    if (b.containsKey('pinned')) {
      sets.add('pinned=@pin');
      params['pin'] = optBool(b, 'pinned', false);
    }
    if (b.containsKey('tags')) {
      sets.add('tags=@tags');
      params['tags'] = _tags(b);
    }
    if (sets.isEmpty) throw ApiException.badRequest('no fields to update');
    sets.add('last_editor_id=@editor');
    final rows = await db.query(
        'UPDATE notes SET ${sets.join(', ')} WHERE id=@id RETURNING *', params);
    return jsonOk(noteJson(rows.first));
  }

  Future<Response> archiveNote(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    await _note(id, hid);
    await db.query('UPDATE notes SET archived_at=now() WHERE id=@id', {'id': id});
    return jsonOk({'id': id, 'archived': true});
  }

  // ---------------- Reminders ----------------

  Map<String, Object?> reminderJson(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'household_id': r['household_id'].toString(),
        'kind': r['kind'],
        'title': r['title'],
        'body': r['body'],
        'scheduled_for': asDateTime(r['scheduled_for'])?.toIso8601String(),
        'status': r['status'],
        'snoozed_until': asDateTime(r['snoozed_until'])?.toIso8601String(),
        'bill_id': r['bill_id']?.toString(),
        'bill_occurrence_id': r['bill_occurrence_id']?.toString(),
        'grocery_item_id': r['grocery_item_id']?.toString(),
        'assigned_to': r['assigned_to']?.toString(),
        'created_by': r['created_by']?.toString(),
        'completed_by': r['completed_by']?.toString(),
        'completed_at': asDateTime(r['completed_at'])?.toIso8601String(),
      };

  Future<Map<String, Object?>> _reminder(String id, String hid) async {
    final r = await db.queryOne(
        'SELECT * FROM reminders WHERE id=@id AND household_id=@h',
        {'id': id, 'h': hid});
    if (r == null) throw ApiException.notFound('reminder not found');
    return r;
  }

  Future<Response> listReminders(Request req, AuthUser user) async {
    final hid = await resolveHousehold(
        auth, user, req.url.queryParameters['household_id']);
    final page = Page.fromRequest(req);
    final status = req.url.queryParameters['status'] ?? 'pending';
    final rows = await db.query('''
      SELECT * FROM reminders
      WHERE household_id=@h AND (@st::text IS NULL OR status=@st::text)
      ORDER BY scheduled_for ASC
      LIMIT @lim OFFSET @off
    ''', {'h': hid, 'st': status == 'all' ? null : status, 'lim': page.limit + 1, 'off': page.offset});
    return jsonOk(page.envelope(rows.map(reminderJson).toList(), rows.length));
  }

  Future<Response> createReminder(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final title = reqString(b, 'title');
    final scheduledRaw = b['scheduled_for'];
    if (scheduledRaw is! String) {
      throw ApiException.unprocessable('scheduled_for (ISO datetime) is required');
    }
    final scheduled = DateTime.tryParse(scheduledRaw);
    if (scheduled == null) {
      throw ApiException.unprocessable('scheduled_for must be an ISO datetime');
    }
    final assigned = optString(b, 'assigned_to');
    if (assigned != null) {
      final role = await auth.memberRole(hid, assigned);
      if (role == null) throw ApiException.unprocessable('assigned_to is not a household member');
    }
    final dedupe = optString(b, 'dedupe_key') ??
        'standalone:${DateTime.now().microsecondsSinceEpoch}:$title';
    final rows = await db.query('''
      INSERT INTO reminders(household_id, kind, title, body, scheduled_for,
        assigned_to, created_by, dedupe_key)
      VALUES (@h,'standalone',@t,@body,@sched,@asg,@by,@dk)
      ON CONFLICT (dedupe_key) DO NOTHING
      RETURNING *
    ''', {
      'h': hid, 't': title, 'body': optString(b, 'body'),
      'sched': scheduled.toUtc(), 'asg': assigned, 'by': user.id, 'dk': dedupe,
    });
    if (rows.isEmpty) throw ApiException.conflict('duplicate reminder');
    return jsonOk(reminderJson(rows.first), status: 201);
  }

  Future<Response> completeReminder(
      Request req, AuthUser user, String id) async {
    final b = req.contentLength == 0 ? <String, Object?>{} : await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final cur = await _reminder(id, hid);
    if (cur['status'] == 'done') {
      throw ApiException.conflict('reminder already completed');
    }
    final rows = await db.query('''
      UPDATE reminders SET status='done', completed_by=@by, completed_at=now()
      WHERE id=@id RETURNING *
    ''', {'by': user.id, 'id': id});
    return jsonOk(reminderJson(rows.first));
  }

  Future<Response> snoozeReminder(Request req, AuthUser user, String id) async {
    final b = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, b['household_id']?.toString());
    final cur = await _reminder(id, hid);
    if (cur['status'] == 'done') {
      throw ApiException.conflict('reminder already completed');
    }
    DateTime until;
    final raw = b['until'] ?? b['snoozed_until'];
    if (raw is String && DateTime.tryParse(raw) != null) {
      until = DateTime.parse(raw).toUtc();
    } else {
      final days = optNum(b, 'days')?.toInt() ?? 1;
      if (days < 1 || days > 365) {
        throw ApiException.unprocessable('days must be 1..365');
      }
      until = DateTime.now().toUtc().add(Duration(days: days));
    }
    final rows = await db.query('''
      UPDATE reminders SET status='snoozed', snoozed_until=@u
      WHERE id=@id RETURNING *
    ''', {'u': until, 'id': id});
    return jsonOk(reminderJson(rows.first));
  }
}
