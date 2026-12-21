import 'dart:async';

import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'helpers.dart';
import 'mailer.dart';
import 'security.dart';
import 'telegram.dart';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// "8 Dec 2026", for text people read.
String _plainDate(DateTime d) => '${d.day} ${_months[d.month - 1]} ${d.year}';

/// 1.000 → "1", 2.500 → "2.5".
String _qty(Object? v) {
  final n = asDouble(v);
  if (n == null) return '${v ?? ''}';
  return n == n.roundToDouble() ? '${n.round()}' : '$n';
}

/// One reminder-generation + delivery pass (task 1.7/1.8).
/// Safe to re-run: generation dedupes on `dedupe_key`, deliveries on
/// UNIQUE(reminder_id, channel, recipient_id).
Future<Map<String, Object?>> runReminderTick(
  Db db, {
  TelegramBot? telegram,
  Mailer? mailer,
  DateTime? nowOverride,
}) async {
  final now = (nowOverride ?? DateTime.now()).toUtc();
  var created = 0;
  var delivered = 0;

  Future<bool> insertReminder(Map<String, Object?> p) async {
    final rows = await db.query('''
      INSERT INTO reminders(household_id, kind, title, body, scheduled_for,
        bill_id, bill_occurrence_id, grocery_item_id, assigned_to, dedupe_key)
      VALUES (@h,@kind,@title,@body,@sched,@bill,@occ,@groc,@asg,@dk)
      ON CONFLICT (dedupe_key) DO NOTHING
      RETURNING id
    ''', p);
    return rows.isNotEmpty;
  }

  // Snoozed reminders whose time has come return to the inbox, and their
  // delivery rows are cleared so they notify again.
  await db.query('''
    WITH woken AS (
      UPDATE reminders SET status='pending', scheduled_for=snoozed_until, snoozed_until=NULL
      WHERE status='snoozed' AND snoozed_until <= @now
      RETURNING id
    )
    DELETE FROM notification_deliveries WHERE reminder_id IN (SELECT id FROM woken)
  ''', {'now': now});

  final households = await db.query('SELECT id, timezone FROM households');
  for (final h in households) {
    final hid = h['id'].toString();
    final tz = (h['timezone'] as String?) ?? 'UTC';
    final today = householdToday(tz, now);

    // --- ensure horizon + bill reminders ---
    final bills = await db.query('''
      SELECT * FROM bills WHERE household_id=@h AND archived_at IS NULL AND is_active
    ''', {'h': hid});
    for (final bill in bills) {
      await ensureOccurrences(db.query, bill, today);
      final leads = asIntList(bill['reminder_lead_days']);
      if (leads.isEmpty) continue;
      final maxLead = leads.reduce((a, b) => a > b ? a : b);
      final horizonDate = today.add(Duration(days: maxLead + 2));
      final occs = await db.query('''
        SELECT * FROM bill_occurrences
        WHERE bill_id=@b AND status<>'paid' AND due_date <= @hor
        ORDER BY due_date
      ''', {'b': bill['id'].toString(), 'hor': horizonDate});
      for (final occ in occs) {
        final due = asDate(occ['due_date'])!;
        DateTime schedule(int lead) =>
            atNineAmHousehold(due.subtract(Duration(days: lead)), tz);
        // A bill added late has several lead times already behind it. Only
        // the latest of those is worth sending, not all of them at once.
        final passed = leads.where((l) => !schedule(l).isAfter(now));
        final latestPassed =
            passed.isEmpty ? null : passed.reduce((a, b) => a < b ? a : b);
        final expected = asInt(occ['expected_amount_cents']) ??
            asInt(bill['expected_amount_cents']);
        for (final lead in leads) {
          final schedAt = schedule(lead);
          final late = !schedAt.isAfter(now);
          if (late && lead != latestPassed) continue;
          final daysLeft = late ? due.difference(today).inDays : lead;
          if (await insertReminder({
            'h': hid,
            'kind': 'bill',
            'title': daysLeft < 0
                ? '${bill['name']} is overdue'
                : daysLeft == 0
                    ? '${bill['name']} is due today'
                    : '${bill['name']} due in $daysLeft day${daysLeft == 1 ? '' : 's'}',
            'body': [
              if ((bill['provider'] as String?)?.isNotEmpty ?? false)
                bill['provider'],
              'due ${_plainDate(due)}',
              if (expected != null)
                'expected ${bill['currency']} ${(expected / 100).toStringAsFixed(2)}',
            ].join(' · '),
            'sched': late ? now : schedAt,
            'bill': bill['id'].toString(),
            'occ': occ['id'].toString(),
            'groc': null,
            'asg': null,
            'dk': 'bill:${occ['id']}:$lead',
          })) {
            created++;
          }
        }
      }
    }

    // --- grocery expiry reminders ---
    final expiring = await db.query('''
      SELECT * FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL AND expiry_date IS NOT NULL
        AND quantity > 0 AND expiry_date >= @from AND expiry_date <= @to
    ''', {
      'h': hid,
      'from': today.subtract(const Duration(days: 1)),
      'to': today.add(const Duration(days: 2)),
    });
    for (final it in expiring) {
      final exp = asDate(it['expiry_date'])!;
      final sched = atNineAmHousehold(exp.subtract(const Duration(days: 1)), tz);
      if (await insertReminder({
        'h': hid,
        'kind': 'expiry',
        'title': '${it['name']} expires ${isoDate(exp)}',
        'body': '${it['location']} · ${_qty(it['quantity'])} ${it['unit']} left',
        'sched': sched.isBefore(now) ? now : sched,
        'bill': null,
        'occ': null,
        'groc': it['id'].toString(),
        'asg': null,
        'dk': 'exp:${it['id']}:${isoDate(exp)}',
      })) {
        created++;
      }
    }

    // --- low-stock reminders ---
    final low = await db.query('''
      SELECT * FROM grocery_items
      WHERE household_id=@h AND archived_at IS NULL
        AND low_stock_threshold IS NOT NULL AND quantity < low_stock_threshold
    ''', {'h': hid});
    for (final it in low) {
      // One open reminder per item is enough.
      final open = await db.queryOne(
          "SELECT id FROM reminders WHERE grocery_item_id=@i AND kind='low_stock' AND status<>'done' LIMIT 1",
          {'i': it['id'].toString()});
      if (open != null) continue;
      final lastMv = await db.queryOne('''
        SELECT id FROM stock_movements WHERE grocery_item_id=@i
        ORDER BY created_at DESC LIMIT 1
      ''', {'i': it['id'].toString()});
      final mvKey = lastMv?['id']?.toString() ??
          asDateTime(it['updated_at'])?.toIso8601String() ??
          'none';
      if (await insertReminder({
        'h': hid,
        'kind': 'low_stock',
        'title': '${it['name']} is below minimum',
        'body':
            '${it['location']} · ${_qty(it['quantity'])} ${it['unit']} left (minimum ${_qty(it['low_stock_threshold'])})',
        'sched': now,
        'bill': null,
        'occ': null,
        'groc': it['id'].toString(),
        'asg': null,
        'dk': 'low:${it['id']}:$mvKey',
      })) {
        created++;
      }
    }
  }

  // --- delivery pass ---
  // Already-delivered rows are excluded, otherwise 100 old open reminders
  // would fill the batch forever and nothing new would be sent.
  final due = await db.query('''
    SELECT * FROM reminders r
    WHERE r.status='pending' AND r.scheduled_for <= @now
      AND NOT EXISTS (SELECT 1 FROM notification_deliveries d WHERE d.reminder_id=r.id)
    ORDER BY r.scheduled_for LIMIT 100
  ''', {'now': now});
  for (final r in due) {
    final hid = r['household_id'].toString();
    List<Map<String, Object?>> recipients;
    final assigned = r['assigned_to']?.toString();
    if (assigned != null) {
      final u = await db.queryOne(
          'SELECT id, telegram_chat_id, email FROM users WHERE id=@id AND is_active',
          {'id': assigned});
      recipients = u == null ? [] : [u];
    } else {
      recipients = await db.query('''
        SELECT u.id, u.telegram_chat_id, u.email FROM household_members hm
        JOIN users u ON u.id = hm.user_id
        WHERE hm.household_id=@h AND u.is_active
      ''', {'h': hid});
    }
    final text = [
      r['title'].toString(),
      if ((r['body'] as String?)?.isNotEmpty ?? false) r['body'].toString(),
    ].join('\n');

    for (final u in recipients) {
      final uid = u['id'].toString();
      final ins = await db.query('''
        INSERT INTO notification_deliveries(reminder_id, channel, recipient_id, status, sent_at)
        VALUES (@r,'in_app',@u,'sent',@now)
        ON CONFLICT (reminder_id, channel, recipient_id) DO NOTHING
        RETURNING id
      ''', {'r': r['id'].toString(), 'u': uid, 'now': now});
      if (ins.isNotEmpty) delivered++;

      final chatId = asInt(u['telegram_chat_id']);
      if (telegram != null && chatId != null) {
        // Claim-first: insert the delivery row before sending so a re-tick
        // (or an overlapping tick) can never send the same reminder twice.
        final claim = await db.query('''
          INSERT INTO notification_deliveries(reminder_id, channel, recipient_id, status, error)
          VALUES (@r,'telegram',@u,'failed','pending')
          ON CONFLICT (reminder_id, channel, recipient_id) DO NOTHING
          RETURNING id
        ''', {'r': r['id'].toString(), 'u': uid});
        if (claim.isNotEmpty) {
          Object? lastErr;
          String? extId;
          var ok = false;
          for (var attempt = 0; attempt < 3 && !ok; attempt++) {
            try {
              extId = await telegram.sendMessage(chatId, text);
              ok = true;
            } catch (e) {
              lastErr = e;
              if (attempt < 2) {
                await Future<void>.delayed(
                    Duration(milliseconds: 50 * (attempt + 1)));
              }
            }
          }
          await db.query('''
            UPDATE notification_deliveries
            SET status=@st, external_id=@ext, error=@err, sent_at=@now
            WHERE id=@id
          ''', {
            'st': ok ? 'sent' : 'failed',
            'ext': extId,
            'err': ok ? null : '$lastErr',
            'now': ok ? now : null,
            'id': claim.first['id'].toString(),
          });
          if (ok) delivered++;
        }
      }

      // Email channel (Phase 3): same claim-first pattern as Telegram.
      final email = u['email']?.toString();
      if (mailer != null && email != null && email.isNotEmpty) {
        final claim = await db.query('''
          INSERT INTO notification_deliveries(reminder_id, channel, recipient_id, status, error)
          VALUES (@r,'email',@u,'failed','pending')
          ON CONFLICT (reminder_id, channel, recipient_id) DO NOTHING
          RETURNING id
        ''', {'r': r['id'].toString(), 'u': uid});
        if (claim.isNotEmpty) {
          Object? lastErr;
          var ok = false;
          for (var attempt = 0; attempt < 3 && !ok; attempt++) {
            try {
              await mailer.send(email, r['title'].toString(), text);
              ok = true;
            } catch (e) {
              lastErr = e;
              if (attempt < 2) {
                await Future<void>.delayed(
                    Duration(milliseconds: 50 * (attempt + 1)));
              }
            }
          }
          await db.query('''
            UPDATE notification_deliveries
            SET status=@st, error=@err, sent_at=@now
            WHERE id=@id
          ''', {
            'st': ok ? 'sent' : 'failed',
            'err': ok ? null : '$lastErr',
            'now': ok ? now : null,
            'id': claim.first['id'].toString(),
          });
          if (ok) delivered++;
        }
      }
    }
  }
  return {'created': created, 'delivered': delivered, 'due_checked': due.length};
}

final _linkLimiter = RateLimiter(maxAttempts: 5);
// Across all chats, so a code cannot be guessed from many accounts at once.
final _linkGlobal = RateLimiter(maxAttempts: 50);

/// Handles one poll batch: `/link <code>` and `/start`. Returns next offset.
Future<int> processTelegramUpdates(Db db, TelegramBot bot, int offset) async {
  final updates = await bot.pollUpdates(offset);
  var next = offset;
  for (final u in updates) {
    if (u.updateId >= next) next = u.updateId + 1;
    final text = u.text.trim();
    try {
      if (text.startsWith('/link')) {
        final code = text.length > 5 ? text.substring(5).trim() : '';
        if (code.isEmpty) {
          await bot.sendMessage(u.chatId, 'Usage: /link <6-digit code from HomeOps Settings>');
          continue;
        }
        // 6-digit codes are guessable without a limit.
        if (!_linkLimiter.allow('${u.chatId}', DateTime.now().toUtc()) ||
            !_linkGlobal.allow('all', DateTime.now().toUtc())) {
          await bot.sendMessage(u.chatId, 'Too many attempts. Try again later.');
          continue;
        }
        final user = await db.queryOne('''
          SELECT id FROM users
          WHERE telegram_link_code_hash=@h AND telegram_link_expires_at > @now
        ''', {'h': sha256Hex(code), 'now': DateTime.now().toUtc()});
        if (user == null) {
          await bot.sendMessage(u.chatId, 'Code invalid or expired. Generate a new one in HomeOps → Settings → Telegram.');
        } else {
          await db.query('''
            UPDATE users SET telegram_chat_id=@c, telegram_link_code_hash=NULL,
                   telegram_link_expires_at=NULL WHERE id=@u
          ''', {'c': u.chatId, 'u': user['id'].toString()});
          await bot.sendMessage(u.chatId, 'HomeOps linked. You will receive bill, expiry and low-stock reminders here.');
        }
      } else if (text.startsWith('/start')) {
        await bot.sendMessage(u.chatId,
            'HomeOps reminders bot. Create a link code in HomeOps → Settings → Telegram, then send /link <code>.');
      }
    } catch (_) {
      // best-effort replies; the poll offset still advances
    }
  }
  return next;
}

/// Long-running Telegram poll loop (started unawaited from bin/server.dart
/// only when TELEGRAM_BOT_TOKEN is configured).
Future<void> telegramLoop(Db db, TelegramBot bot) async {
  var offset = 0;
  while (true) {
    try {
      offset = await processTelegramUpdates(db, bot, offset);
    } catch (_) {
      await Future<void>.delayed(const Duration(seconds: 5));
    }
  }
}
