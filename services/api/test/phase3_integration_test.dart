import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/mailer.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/workers.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// Phase 3 integration: batches (3.1a), trends+receipts (3.3), email (3.4).
/// Requires DATABASE_URL (disposable DB), serialized via dart_test.yaml.
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('phase3 (real Postgres + HTTP)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late String adminToken;
    late String householdId;
    late Directory receiptsDir;

    String iso(DateTime d) =>
        '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token, bool raw = false}) async {
      final headers = {'content-type': 'application/json'};
      if (token != null) headers['authorization'] = 'Bearer $token';
      final uri = Uri.parse('$base$path');
      final encoded = body == null ? null : jsonEncode(body);
      late http.Response res;
      if (method == 'GET') {
        res = await http.get(uri, headers: headers);
      } else if (method == 'POST') {
        res = await http.post(uri, headers: headers, body: encoded);
      } else if (method == 'DELETE') {
        res = await http.delete(uri, headers: headers);
      } else {
        throw ArgumentError(method);
      }
      if (raw) return (res.statusCode, {'body_bytes': res.bodyBytes.length});
      return (
        res.statusCode,
        res.body.isEmpty
            ? <String, dynamic>{}
            : (jsonDecode(res.body) as Map<String, dynamic>)
      );
    }

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes,
          stock_movements, shopping_items, shopping_lists, grocery_batches,
          grocery_items, receipt_files, bill_occurrences, bills, categories,
          invites, sessions, household_members, users, households,
          server_actions, server_services, server_hosts CASCADE
      ''');
      receiptsDir = await Directory.systemTemp.createTemp('homeops_receipts');
      final config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        dockerApiUrl: 'none',
        receiptsDir: receiptsDir.path,
      );
      await AuthService(db, config).bootstrapIfEmpty(
        email: 'admin@home.test',
        password: 'admin-password-1',
        displayName: 'Admin',
        timezone: 'UTC',
        currency: 'INR',
      );
      server = await shelf_io.serve(HomeOpsApp(config, db).call, '127.0.0.1', 0);
      base = 'http://${server.address.host}:${server.port}';
      final login = await call('POST', '/auth/login', body: {
        'email': 'admin@home.test',
        'password': 'admin-password-1',
      });
      expect(login.$1, 200, reason: login.$2.toString());
      adminToken = login.$2['access_token'] as String;
      householdId =
          ((login.$2['memberships'] as List).first as Map)['id'] as String;
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
      if (await receiptsDir.exists()) {
        await receiptsDir.delete(recursive: true);
      }
    });

    test('batches: restock creates batch, consume takes earliest expiry first', () async {
      final now = DateTime.now().toUtc();
      final e1 = iso(now.add(const Duration(days: 1)));
      final e2 = iso(now.add(const Duration(days: 10)));
      final created = await call('POST', '/grocery-items', token: adminToken, body: {
        'household_id': householdId,
        'name': 'Milk',
        'location': 'fridge',
        'unit': 'L',
        'quantity': 1,
        'low_stock_threshold': 2,
        'expiry_date': e1,
      });
      expect(created.$1, 201, reason: created.$2.toString());
      final itemId = created.$2['id'] as String;
      expect((created.$2['batches'] as List).length, 1);

      final restocked = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {
        'delta': 2,
        'kind': 'restock',
        'expiry_date': e2,
      });
      expect(restocked.$1, 200, reason: restocked.$2.toString());
      expect(restocked.$2['item']['quantity'], 3);
      expect(restocked.$2['item']['expiry_date'], e1);
      final batches = restocked.$2['item']['batches'] as List;
      expect(batches.length, 2);
      final secondBatchId =
          batches.firstWhere((b) => b['expiry_date'] == e2)['id'] as String;

      // Consume 1 -> earliest-expiry (e1) batch empties; item expiry moves to e2.
      final consumed = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {'delta': -1, 'kind': 'consume'});
      expect(consumed.$1, 200, reason: consumed.$2.toString());
      final afterConsume = consumed.$2['item'];
      expect(afterConsume['quantity'], 2);
      expect(afterConsume['expiry_date'], e2);
      final bAfter = afterConsume['batches'] as List;
      expect(bAfter.firstWhere((b) => b['expiry_date'] == e1)['quantity'], 0);
      expect(bAfter.firstWhere((b) => b['id'] == secondBatchId)['quantity'], 2);

      // Explicit batch consumption.
      final explicit = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {
        'delta': -1,
        'kind': 'consume',
        'batch_id': secondBatchId,
      });
      expect(explicit.$1, 200, reason: explicit.$2.toString());
      expect(explicit.$2['movement']['batch_id'], secondBatchId);
      expect(explicit.$2['item']['quantity'], 1);

      // Beyond available in the named batch -> 422.
      final tooMuch = await call('POST', '/grocery-items/$itemId/adjust',
          token: adminToken, body: {
        'delta': -5,
        'kind': 'consume',
        'batch_id': secondBatchId,
      });
      expect(tooMuch.$1, 422);

      final listed = await call('GET', '/grocery-items/$itemId/batches',
          token: adminToken);
      expect(listed.$1, 200);
      expect((listed.$2['items'] as List).length, 2);
    });

    test('trends + receipts: totals, upload validation, download, delete', () async {
      final now = DateTime.now().toUtc();
      final anchor = now.day.clamp(1, 28);
      final created = await call('POST', '/bills', token: adminToken, body: {
        'household_id': householdId,
        'name': 'Water',
        'provider': 'Water Utility',
        'interval_months': 1,
        'anchor_day': anchor,
        'expected_amount_cents': 62000,
        'currency': 'INR',
      });
      expect(created.$1, 201, reason: created.$2.toString());
      final billId = created.$2['id'] as String;
      final occId = created.$2['next_occurrence']['id'] as String;
      final paid = await call('POST', '/bills/$billId/occurrences/$occId/pay',
          token: adminToken, body: {
        'paid_amount_cents': 62000,
        'paid_at': iso(now),
        'payment_method': 'UPI',
      });
      expect(paid.$1, 200, reason: paid.$2.toString());

      final trends = await call('GET', '/bills/trends?bill_id=$billId&months=3',
          token: adminToken);
      expect(trends.$1, 200, reason: trends.$2.toString());
      final months = trends.$2['months'] as List;
      expect(months.length, 3);
      final current = months.lastWhere((m) => m['month'] == iso(now).substring(0, 7));
      expect(current['total_cents'], 62000);
      expect(current['count'], 1);
      expect(months.first['total_cents'], 0);

      // Receipt upload: minimal PNG signature + payload.
      final png = <int>[137, 80, 78, 71, 13, 10, 26, 10, 1, 2, 3, 4];
      final up = await call('POST', '/bills/$billId/occurrences/$occId/receipts',
          token: adminToken, body: {
        'filename': 'water bill.png',
        'content_type': 'image/png',
        'content_base64': base64Encode(png),
      });
      expect(up.$1, 201, reason: up.$2.toString());
      final receiptId = up.$2['id'] as String;
      expect(up.$2['size_bytes'], png.length);

      // Magic mismatch -> 422. Oversize -> 422.
      final badMagic = await call('POST', '/bills/$billId/occurrences/$occId/receipts',
          token: adminToken, body: {
        'filename': 'x.jpg',
        'content_type': 'image/jpeg',
        'content_base64': base64Encode(png),
      });
      expect(badMagic.$1, 422);
      final big = base64Encode(List<int>.filled(2000001, 1));
      final tooBig = await call('POST', '/bills/$billId/occurrences/$occId/receipts',
          token: adminToken, body: {
        'filename': 'big.png',
        'content_type': 'image/png',
        'content_base64': big,
      });
      expect(tooBig.$1, 422);

      final list = await call('GET', '/bills/$billId/occurrences/$occId/receipts',
          token: adminToken);
      expect((list.$2['items'] as List).length, 1);

      final content = await call('GET', '/receipts/$receiptId/content',
          token: adminToken, raw: true);
      expect(content.$1, 200);
      expect(content.$2['body_bytes'], png.length);
      final onDisk = await File(
              '${receiptsDir.path}/$householdId/$occId/${up.$2['filename']}')
          .exists();
      expect(onDisk, isFalse); // storage name is stamped, not the raw filename
      final stored = await db.queryOne(
          'SELECT storage_path FROM receipt_files WHERE id=@id', {'id': receiptId});
      expect(await File('${receiptsDir.path}/${stored!['storage_path']}').exists(),
          isTrue);

      final del = await call('DELETE', '/receipts/$receiptId', token: adminToken);
      expect(del.$1, 200);
      final gone = await call('GET', '/receipts/$receiptId/content',
          token: adminToken, raw: true);
      expect(gone.$1, 404);
    });

    test('email channel delivers once via fake mailer (claim-first)', () async {
      final rem = await call('POST', '/reminders', token: adminToken, body: {
        'household_id': householdId,
        'title': 'Email me about the plumber',
        'scheduled_for': DateTime.now().toUtc().toIso8601String(),
      });
      expect(rem.$1, 201, reason: rem.$2.toString());
      final fake = FakeMailer();
      await runReminderTick(db, mailer: fake);
      final hits =
          fake.sent.where((m) => m.subject.contains('plumber')).toList();
      expect(hits.length, 1);
      expect(hits.first.to, 'admin@home.test');
      await runReminderTick(db, mailer: fake);
      expect(fake.sent.where((m) => m.subject.contains('plumber')).length, 1);
      final rows = await db.query('''
        SELECT count(*) AS c FROM notification_deliveries d
        JOIN reminders r ON r.id = d.reminder_id
        WHERE d.channel='email' AND r.title LIKE '%plumber%' AND d.status='sent'
      ''');
      expect(int.parse('${rows.first['c']}'), 1);
    });
  });
}
