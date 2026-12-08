import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/telegram.dart';
import 'package:homeops_api/src/workers.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// Full-stack integration test against a real Postgres (task 1.2–1.12 gates).
/// Requires DATABASE_URL pointing at a disposable database, e.g.:
///   docker run --rm -e POSTGRES_PASSWORD=pw -e POSTGRES_DB=homeops_test -p 55432:5432 postgres:16-alpine
///   DATABASE_URL=postgresql://postgres:pw@127.0.0.1:55432/homeops_test dart test test/integration_test.dart
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('integration (real Postgres + HTTP)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late String adminToken;
    late String adminRefresh;
    late String householdId;

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token}) async {
      final uri = Uri.parse('$base$path');
      final headers = {'content-type': 'application/json'};
      if (token != null) headers['authorization'] = 'Bearer $token';
      final encoded = body == null ? null : jsonEncode(body);
      http.Response res;
      if (method == 'GET') {
        res = await http.get(uri, headers: headers);
      } else if (method == 'POST') {
        res = await http.post(uri, headers: headers, body: encoded);
      } else if (method == 'PATCH') {
        res = await http.patch(uri, headers: headers, body: encoded);
      } else if (method == 'DELETE') {
        res = await http.delete(uri, headers: headers);
      } else {
        throw ArgumentError(method);
      }
      final decoded = res.body.isEmpty
          ? <String, dynamic>{}
          : (jsonDecode(res.body) as Map<String, dynamic>);
      return (res.statusCode, decoded);
    }

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      // Clean slate for the disposable test DB.
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes,
          stock_movements, shopping_items, shopping_lists, grocery_items,
          bill_occurrences, bills, categories, invites, sessions,
          household_members, users, households CASCADE
      ''');
      final config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
      );
      final auth = AuthService(db, config);
      final created = await auth.bootstrapIfEmpty(
        email: 'admin@home.test',
        password: 'admin-password-1',
        displayName: 'Admin',
        timezone: 'UTC',
        currency: 'INR',
      );
      expect(created, isTrue);
      final app = HomeOpsApp(config, db);
      server = await shelf_io.serve(app.call, '127.0.0.1', 0);
      base = 'http://${server.address.host}:${server.port}';
      final login = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'admin-password-1',
      });
      expect(login.$1, 200, reason: login.$2.toString());
      adminToken = login.$2['access_token'] as String;
      adminRefresh = login.$2['refresh_token'] as String;
      householdId =
          ((login.$2['memberships'] as List).first as Map)['id'] as String;
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
    });

    test('health + bad login + refresh rotation & reuse detection', () async {
      final health = await call('GET', '/health');
      expect(health.$1, 200);
      expect(health.$2['status'], 'ok');

      final bad = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'nope-nope',
      });
      expect(bad.$1, 401);

      final rot = await call('POST', '/auth/refresh',
          body: {'refresh_token': adminRefresh});
      expect(rot.$1, 200, reason: rot.$2.toString());
      final newRefresh = rot.$2['refresh_token'] as String;
      // Reuse of the OLD token -> 401 and family revoked...
      final reuse = await call('POST', '/auth/refresh',
          body: {'refresh_token': adminRefresh});
      expect(reuse.$1, 401);
      // ...so the rotated token is dead too.
      final afterRevoke = await call('POST', '/auth/refresh',
          body: {'refresh_token': newRefresh});
      expect(afterRevoke.$1, 401);
      // Log back in for the remaining tests.
      final login = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'admin-password-1',
      });
      adminToken = login.$2['access_token'] as String;
    });

    test('bills: variable + fixed, pay, last-paid, history, double-pay 409', () async {
      final now = DateTime.now().toUtc();
      String iso(DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final anchor = now.day.clamp(1, 28);

      final created = await call('POST', '/bills', token: adminToken, body: {
        'household_id': householdId,
        'name': 'Electricity',
        'provider': 'Power Utility',
        'interval_months': 1,
        'anchor_day': anchor,
        'expected_amount_cents': 124000,
        'currency': 'INR',
        'reminder_lead_days': [7, 1, 0],
      });
      expect(created.$1, 201, reason: created.$2.toString());
      final bill = created.$2;
      final billId = bill['id'] as String;
      final next = bill['next_occurrence'] as Map<String, dynamic>;
      expect(next['due_date'], iso(DateTime.utc(now.year, now.month, anchor)));
      final occId = next['id'] as String;

      // Partial pay, then top-up to full.
      final partial = await call('POST', '/bills/$billId/occurrences/$occId/pay',
          token: adminToken, body: {
        'paid_amount_cents': 40000,
        'paid_at': iso(now),
        'payment_method': 'UPI',
      });
      expect(partial.$1, 200, reason: partial.$2.toString());
      expect(partial.$2['status'], 'partial');

      final paid = await call('POST', '/bills/$billId/occurrences/$occId/pay',
          token: adminToken, body: {
        'paid_amount_cents': 84000,
        'paid_at': iso(now),
        'payment_method': 'UPI',
        'reference': 'ref-4821',
      });
      expect(paid.$1, 200);
      expect(paid.$2['status'], 'paid');
      expect(paid.$2['paid_amount_cents'], 124000);

      final again = await call('POST', '/bills/$billId/occurrences/$occId/pay',
          token: adminToken, body: {'paid_amount_cents': 1});
      expect(again.$1, 409);

      final detail = await call('GET', '/bills/$billId', token: adminToken);
      expect(detail.$1, 200);
      expect(detail.$2['last_paid']['paid_amount_cents'], 124000);
      expect(detail.$2['last_paid']['paid_at'], iso(now));
      final history = detail.$2['history'] as List;
      expect(history.length, greaterThan(1)); // paid + generated future months
      // Next occurrence exists exactly once for next month.
      final occs = await call('GET', '/bills/$billId/occurrences?limit=100',
          token: adminToken);
      final dues = (occs.$2['items'] as List).map((o) => o['due_date']).toList();
      expect(dues.toSet().length, dues.length);
    });

    test('grocery: low-stock flag, adjust floor, ledger, shopping from low', () async {
      final now = DateTime.now().toUtc();
      String iso(DateTime d) =>
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final expiry = iso(now.add(const Duration(days: 1)));
      final created = await call('POST', '/grocery-items', token: adminToken, body: {
        'household_id': householdId,
        'name': 'Milk',
        'location': 'fridge',
        'unit': 'L',
        'quantity': 1,
        'low_stock_threshold': 2,
        'expiry_date': expiry,
      });
      expect(created.$1, 201, reason: created.$2.toString());
      expect(created.$2['is_low_stock'], isTrue);
      expect(created.$2['expiry_status'], 'expiring_soon');
      final itemId = created.$2['id'] as String;

      final dup = await call('POST', '/grocery-items', token: adminToken, body: {
        'household_id': householdId,
        'name': 'milk',
        'location': 'fridge',
        'unit': 'L',
      });
      expect(dup.$1, 409);

      final belowZero = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {'delta': -5, 'kind': 'consume'});
      expect(belowZero.$1, 422);

      final consumed = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {'delta': -0.5, 'kind': 'consume'});
      expect(consumed.$1, 200, reason: consumed.$2.toString());
      expect(consumed.$2['item']['quantity'], 0.5);

      final shop = await call('POST', '/shopping-lists/from-low-stock',
          token: adminToken, body: {'household_id': householdId});
      expect(shop.$1, 201, reason: shop.$2.toString());
      final items = shop.$2['items'] as List;
      expect(items.any((i) => i['name'] == 'Milk'), isTrue);

      final dupShop = await call('POST', '/shopping-lists/from-low-stock',
          token: adminToken, body: {'household_id': householdId});
      expect(dupShop.$1, 409);

      // Restock via shopping item checks it off and moves stock.
      final milkShopId = items.firstWhere((i) => i['name'] == 'Milk')['id'];
      final listId = shop.$2['id'];
      final restock = await call(
          'POST', '/shopping-lists/$listId/items/$milkShopId/restock',
          token: adminToken, body: {'quantity': 2});
      expect(restock.$1, 200, reason: restock.$2.toString());
      final after = await call('GET', '/grocery-items/$itemId', token: adminToken);
      expect(after.$2['quantity'], 2.5);
    });

    test('notes + standalone reminder + worker tick idempotency + telegram', () async {
      final note = await call('POST', '/notes', token: adminToken, body: {
        'household_id': householdId,
        'title': 'Borewell service',
        'body': 'Book before month end',
        'tags': ['maintenance'],
        'pinned': true,
      });
      expect(note.$1, 201, reason: note.$2.toString());
      final found = await call('GET', '/notes?search=borewell', token: adminToken);
      expect((found.$2['items'] as List).length, 1);

      final rem = await call('POST', '/reminders', token: adminToken, body: {
        'household_id': householdId,
        'title': 'Call plumber',
        'scheduled_for': DateTime.now().toUtc().toIso8601String(),
      });
      expect(rem.$1, 201, reason: rem.$2.toString());

      // Link Telegram via the real /link flow against the fake bot.
      final fake = FakeTelegramBot();
      final link = await call('POST', '/settings/telegram/link-code',
          token: adminToken, body: <String, Object?>{});
      expect(link.$1, 201, reason: link.$2.toString());
      final code = link.$2['code'] as String;
      fake.queued.add(TelegramUpdate(1, 424242, '/link $code'));
      final off = await processTelegramUpdates(db, fake, 0);
      expect(off, 2);
      final u = await db.queryOne(
          'SELECT telegram_chat_id FROM users WHERE email=@e',
          {'e': 'admin@home.test'});
      expect(u?['telegram_chat_id'], 424242);

      final t1 = await runReminderTick(db, telegram: fake);
      expect((t1['created'] as int), greaterThan(0));
      final notesBefore = fake.sent.length;
      final t2 = await runReminderTick(db, telegram: fake);
      // Second tick creates no bill/expiry/low reminders again (dedupe).
      expect(t2['created'], 0);
      expect(fake.sent.length, notesBefore); // no duplicate Telegram sends

      final deliveries = await db.query('''
        SELECT channel, count(*) AS c FROM notification_deliveries
        GROUP BY channel
      ''');
      final byChannel = {
        for (final r in deliveries) r['channel']: int.parse('${r['c']}')
      };
      expect(byChannel['telegram'], greaterThan(0));
      expect(byChannel['in_app'], greaterThan(0));

      final inbox = await call('GET', '/reminders?status=pending', token: adminToken);
      expect((inbox.$2['items'] as List).length, greaterThan(0),
          reason: 'status=${inbox.$1} body=${inbox.$2}');
    });

    test('invites + member RBAC: member cannot delete bills or manage members', () async {
      final inv = await call('POST', '/invites', token: adminToken, body: {
        'household_id': householdId,
        'email': 'member@home.test',
        'role': 'member',
      });
      expect(inv.$1, 201, reason: inv.$2.toString());
      final code = inv.$2['code'] as String;
      final accepted = await call('POST', '/invites/accept', body: {
        'code': code,
        'display_name': 'Member',
        'password': 'member-password-1',
      });
      expect(accepted.$1, 201, reason: accepted.$2.toString());
      final memberToken = accepted.$2['access_token'] as String;

      final bills = await call('GET', '/bills', token: memberToken);
      expect(bills.$1, 200);
      final firstBill = (bills.$2['items'] as List).first;
      final del = await call('DELETE', '/bills/${firstBill['id']}',
          token: memberToken);
      expect(del.$1, 403);

      final members = await call('GET', '/household/members', token: memberToken);
      expect(members.$1, 200);
      expect((members.$2['items'] as List).length, 2);
      final adminId = (members.$2['items'] as List)
          .firstWhere((m) => m['email'] == 'admin@home.test')['id'];
      final patch = await call('PATCH', '/household/members/$adminId',
          token: memberToken, body: {'role': 'member'});
      expect(patch.$1, 403);

      final dash = await call('GET', '/dashboard', token: adminToken);
      expect(dash.$1, 200);
      expect(dash.$2['counts'], isA<Map>());
      expect(dash.$2['counts']['open_reminders'], greaterThan(0));
    });

    test('operator resetPassword: old password dies, sessions revoked', () async {
      final svc = AuthService(
          db,
          Config(
            databaseUrl: dbUrl!,
            jwtSecret: 'integration-test-secret-0123456789',
            migrationsDir: 'migrations',
          ));
      expect(await svc.resetPassword('nobody@home.test', 'whatever-123'), isFalse);
      expect(await svc.resetPassword('admin@home.test', 'brand-new-password-2'), isTrue);

      final oldLogin = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'admin-password-1',
      });
      expect(oldLogin.$1, 401);
      final newLogin = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'brand-new-password-2',
      });
      expect(newLogin.$1, 200, reason: newLogin.$2.toString());
      // Refresh token issued before the reset must be dead (sessions revoked).
      final stale = await call('POST', '/auth/refresh',
          body: {'refresh_token': adminRefresh});
      expect(stale.$1, 401);
    });

    test('from-low-stock with nothing low is a 422, not an empty list', () async {
      final login = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'brand-new-password-2',
      });
      final token = login.$2['access_token'] as String;
      final res = await call('POST', '/shopping-lists/from-low-stock',
          token: token, body: {'household_id': householdId});
      expect(res.$1, 422, reason: res.$2.toString());
      expect(res.$2['message'], contains('No low-stock items'));
    });

    test('profile: me, rename, change password, change email', () async {
      final login = await call('POST', '/auth/login', body: {
        'email': 'member@home.test',
        'password': 'member-password-1',
      });
      expect(login.$1, 200);
      final token = login.$2['access_token'] as String;
      final refresh = login.$2['refresh_token'] as String;

      final me = await call('GET', '/auth/me', token: token);
      expect(me.$1, 200, reason: me.$2.toString());
      expect(me.$2['email'], 'member@home.test');
      expect(me.$2['display_name'], 'Member');
      expect((me.$2['memberships'] as List).first['role'], 'member');

      final renamed = await call('PATCH', '/auth/me', token: token,
          body: {'display_name': 'Renamed Member'});
      expect(renamed.$1, 200);
      expect(renamed.$2['display_name'], 'Renamed Member');

      final wrongPw = await call('POST', '/auth/change-password', token: token,
          body: {'current_password': 'nope-nope', 'new_password': 'new-password-9'});
      expect(wrongPw.$1, 401);

      final changed = await call('POST', '/auth/change-password', token: token,
          body: {
            'current_password': 'member-password-1',
            'new_password': 'new-password-9'
          });
      expect(changed.$1, 200, reason: changed.$2.toString());

      // Sessions revoked: old refresh dies, old password dies, new works.
      final staleRefresh = await call('POST', '/auth/refresh',
          body: {'refresh_token': refresh});
      expect(staleRefresh.$1, 401);
      final oldLogin = await call('POST', '/auth/login', body: {
        'email': 'member@home.test',
        'password': 'member-password-1',
      });
      expect(oldLogin.$1, 401);
      final newLogin = await call('POST', '/auth/login', body: {
        'email': 'member@home.test',
        'password': 'new-password-9',
      });
      expect(newLogin.$1, 200);
      final token2 = newLogin.$2['access_token'] as String;

      final emailChanged = await call('POST', '/auth/change-email',
          token: token2,
          body: {
            'current_password': 'new-password-9',
            'new_email': 'member2@home.test',
          });
      expect(emailChanged.$1, 200, reason: emailChanged.$2.toString());
      final oldEmailLogin = await call('POST', '/auth/login', body: {
        'email': 'member@home.test',
        'password': 'new-password-9',
      });
      expect(oldEmailLogin.$1, 401);
      final newEmailLogin = await call('POST', '/auth/login', body: {
        'email': 'member2@home.test',
        'password': 'new-password-9',
      });
      expect(newEmailLogin.$1, 200);
    });

    test('audit regressions: input errors, pagination, snooze, last admin, reconnect',
        () async {
      final bad = await call('GET', '/bills/not-a-uuid', token: adminToken);
      expect(bad.$1, 422, reason: bad.$2.toString());
      final badType = await call('POST', '/grocery-items', token: adminToken, body: {
        'name': 'T', 'location': 'pantry', 'unit': 'x', 'quantity': '2',
      });
      expect(badType.$1, 422);
      final badDate = await call('POST', '/grocery-items', token: adminToken, body: {
        'name': 'T', 'location': 'pantry', 'unit': 'x', 'expiry_date': '2026-02-30',
      });
      expect(badDate.$1, 422);

      for (var i = 0; i < 3; i++) {
        await call('POST', '/notes', token: adminToken, body: {'title': 'page $i'});
      }
      final first = await call('GET', '/notes?limit=2', token: adminToken);
      expect((first.$2['items'] as List).length, 2);
      expect(first.$2['next_cursor'], isNotNull);
      final rest = await call(
          'GET', '/notes?limit=2&cursor=${first.$2['next_cursor']}',
          token: adminToken);
      expect(rest.$2['items'] as List, isNotEmpty);

      final created = await call('POST', '/reminders', token: adminToken, body: {
        'title': 'wake me',
        'scheduled_for': DateTime.now().toUtc().toIso8601String(),
      });
      final id = created.$2['id'] as String;
      await runReminderTick(db);
      final snoozed = await call('POST', '/reminders/$id/snooze',
          token: adminToken, body: {'days': 1});
      expect(snoozed.$1, 200);
      await runReminderTick(db,
          nowOverride: DateTime.now().add(const Duration(days: 2)));
      final inbox = await call('GET', '/reminders?status=pending&limit=200',
          token: adminToken);
      expect((inbox.$2['items'] as List).map((r) => (r as Map)['id']), contains(id));
      final deliveries = await db.query(
          'SELECT 1 FROM notification_deliveries WHERE reminder_id=@r', {'r': id});
      expect(deliveries, isNotEmpty, reason: 'snoozed reminder notifies again');

      final admins = await call('GET', '/household/members', token: adminToken);
      final me = (admins.$2['items'] as List)
          .cast<Map>()
          .firstWhere((m) => m['email'] == 'admin@home.test');
      final others = (admins.$2['items'] as List).cast<Map>().where(
          (m) => m['role'] == 'admin' && m['id'] != me['id']);
      if (others.isEmpty) {
        final demote = await call('PATCH', '/household/members/${me['id']}',
            token: adminToken, body: {'role': 'member'});
        expect(demote.$1, 422);
      }

      // A dropped database connection is reopened on the next request.
      await db.close();
      final health = await call('GET', '/health');
      expect(health.$1, 200, reason: health.$2.toString());
    });
  });
}
