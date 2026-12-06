import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/docker_client.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/server_poller.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// Phase 2 integration: fake Docker + real Postgres + real HTTP (task 2.6).
/// Requires DATABASE_URL (disposable DB), same as integration_test.dart.
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('server (fake docker + real Postgres)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late Config config;
    late FakeDockerClient fake;
    late ServerPoller poller;
    late String adminToken;
    late String householdId;

    ContainerInfo c(String service, String status,
            {bool running = false, String? health, String project = 'infra'}) =>
        ContainerInfo(
          id: 'id-$service',
          name: 'infra-$service-1',
          image: 'img-$service',
          status: status,
          health: health,
          composeProject: project,
          serviceName: service,
          running: running,
        );

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token}) async {
      final headers = {'content-type': 'application/json'};
      if (token != null) headers['authorization'] = 'Bearer $token';
      final uri = Uri.parse('$base$path');
      final encoded = body == null ? null : jsonEncode(body);
      late http.Response res;
      if (method == 'GET') {
        res = await http.get(uri, headers: headers);
      } else if (method == 'POST') {
        res = await http.post(uri, headers: headers, body: encoded);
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
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes,
          stock_movements, shopping_items, shopping_lists, grocery_items,
          bill_occurrences, bills, categories, invites, sessions,
          household_members, users, households, server_actions,
          server_services, server_hosts CASCADE
      ''');
      config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        dockerApiUrl: 'none',
        dockerAllowList: 'infra/web',
        dockerHostName: 'test-host',
        dockerDiskAlertBytes: 1000,
      );
      final auth = AuthService(db, config);
      await auth.bootstrapIfEmpty(
        email: 'admin@home.test',
        password: 'admin-password-1',
        displayName: 'Admin',
        timezone: 'UTC',
        currency: 'INR',
      );
      fake = FakeDockerClient([
        c('web', 'running', running: true, health: 'healthy'),
        c('db', 'exited'),
        c('cache', 'running', running: true, health: 'unhealthy'),
      ]);
      fake.statsByName['infra-web-1'] = const ContainerStats(95, 1024);
      fake.diskBytes = 5000;
      poller = ServerPoller(db, fake, config);
      final app = HomeOpsApp(config, db, dockerClient: fake);
      server = await shelf_io.serve(app.call, '127.0.0.1', 0);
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
    });

    test('poll snapshots services; down/unhealthy/disk alerts fire once', () async {
      final t0 = DateTime.now().toUtc();
      final r1 = await poller.pollOnce(nowOverride: t0);
      expect(r1['ok'], isTrue);
      expect(r1['services'], 3);

      final services = await call('GET', '/server/services', token: adminToken);
      expect(services.$1, 200, reason: services.$2.toString());
      final items = services.$2['items'] as List;
      expect(items.length, 3);
      final byName = {for (final s in items) s['service_name']: s};
      expect(byName['web']['status'], 'running');
      expect(byName['web']['health'], 'healthy');
      expect(byName['db']['status'], 'exited');
      expect(byName['cache']['health'], 'unhealthy');
      expect(byName['web']['stale'], isFalse);

      Future<int> serverReminders() async {
        final row = await db.queryOne(
            "SELECT count(*) AS c FROM reminders WHERE kind='server'");
        return int.parse('${row!['c']}');
      }

      // db down + cache unhealthy + disk high = 3 alerts at t0 (CPU not yet sustained)
      expect(await serverReminders(), 3);
      final r2 = await poller.pollOnce(
          nowOverride: t0.add(const Duration(minutes: 3)));
      expect(r2['alerts_created'], 0);
      expect(await serverReminders(), 3);
      // CPU sustained >= 5 min -> one more alert
      final r3 = await poller.pollOnce(
          nowOverride: t0.add(const Duration(minutes: 6)));
      expect(r3['alerts_created'], 1);
      expect(await serverReminders(), 4);

      // Recovery completes the open down-alert for db.
      fake.setStatus('db', 'running', running: true);
      await poller.pollOnce(nowOverride: t0.add(const Duration(minutes: 7)));
      final open = await db.queryOne('''
        SELECT count(*) AS c FROM reminders
        WHERE kind='server' AND status='pending' AND dedupe_key LIKE 'serverdown:%:db:%'
      ''');
      expect(int.parse('${open!['c']}'), 0);
    });

    test('actions: admin-only, allow-list, confirm, audit row', () async {
      // No confirm -> 422
      var res = await call('POST', '/server/services/web/restart',
          token: adminToken, body: <String, Object?>{});
      expect(res.$1, 422);
      // Not allow-listed (db) -> 422
      res = await call('POST', '/server/services/db/restart',
          token: adminToken, body: {'confirm': true});
      expect(res.$1, 422);
      // Allow-listed -> 200, fake recorded, audit row written
      res = await call('POST', '/server/services/web/restart',
          token: adminToken, body: {'confirm': true});
      expect(res.$1, 200, reason: res.$2.toString());
      expect(res.$2['status'], 'succeeded');
      expect(fake.actions, contains((action: 'restart', target: 'infra-web-1')));

      final rows = await db.query(
          'SELECT status FROM server_actions WHERE service_name=@s', {'s': 'web'});
      expect(rows.length, 1);
      expect(rows.first['status'], 'succeeded');

      final hosts = await call('GET', '/server/hosts', token: adminToken);
      expect(hosts.$1, 200);
      expect((hosts.$2['items'] as List).first['hostname'], 'test-host');
      expect((hosts.$2['items'] as List).first['stale'], isFalse);
    });

    test('member can read but cannot restart', () async {
      final inv = await call('POST', '/invites', token: adminToken, body: {
        'household_id': householdId,
        'email': 'member2@home.test',
        'role': 'member',
      });
      final accepted = await call('POST', '/invites/accept', body: {
        'code': inv.$2['code'],
        'display_name': 'M2',
        'password': 'member-password-1',
      });
      final memberToken = accepted.$2['access_token'] as String;
      final read = await call('GET', '/server/services', token: memberToken);
      expect(read.$1, 200);
      final act = await call('POST', '/server/services/web/restart',
          token: memberToken, body: {'confirm': true});
      expect(act.$1, 403);
    });

    test('docker down: poll reports not-ok, stale data still served', () async {
      fake.failList = true;
      final r = await poller.pollOnce();
      expect(r['ok'], isFalse);
      fake.failList = false;
      final services = await call('GET', '/server/services', token: adminToken);
      expect(services.$1, 200);
      expect((services.$2['items'] as List).length, 3);
    });
  });
}
