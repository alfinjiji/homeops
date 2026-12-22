import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/system.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// Server → System and Tasks. Needs DATABASE_URL (disposable DB).
void main() {
  group('process store', () {
    test('caps, cleans and expires the list', () {
      final store = ProcessStore();
      final at = DateTime.utc(2026);
      expect(store.latest(at), isNull);
      store.put([
        {'pid': 1, 'name': 'x' * 100, 'user': 'root', 'cpu_pct': 'no', 'rss_bytes': 5, 'cmd': 'secret'},
        {'pid': 'bad'},
        for (var i = 2; i < 60; i++) {'pid': i},
      ], at);
      final list = store.latest(at)!;
      expect(list.length, 39);
      expect(list.first.keys, ['pid', 'name', 'user', 'cpu_pct', 'rss_bytes']);
      expect((list.first['name'] as String).length, 64);
      expect(list.first['cpu_pct'], 0);
      expect(store.latest(at.add(const Duration(minutes: 3))), isNull);
    });
  });

  final dbUrl = Platform.environment['DATABASE_URL'];
  group('system (real Postgres + HTTP)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late Directory state, requests;
    late String admin, member;
    const agentToken = 'agent-test-token-0123456789';

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token}) async {
      final req = http.Request(method, Uri.parse('$base$path'));
      if (token != null) req.headers['authorization'] = 'Bearer $token';
      if (body != null) {
        req.headers['content-type'] = 'application/json';
        req.body = jsonEncode(body);
      }
      final r = await http.Response.fromStream(await req.send());
      return (r.statusCode, jsonDecode(r.body) as Map<String, dynamic>);
    }

    void report(String name, Object? content) => File('${state.path}/$name')
        .writeAsStringSync(content is String ? content : jsonEncode(content));

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, invites, sessions, host_jobs,
          household_members, users, households, server_hosts CASCADE
      ''');
      state = await Directory.systemTemp.createTemp('homeops-state-');
      requests = await Directory.systemTemp.createTemp('homeops-requests-');
      final config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        agentToken: agentToken,
        hostStateDir: state.path,
        hostRequestsDir: requests.path,
      );
      await AuthService(db, config).bootstrapIfEmpty(
          email: 'admin@home.test', password: 'admin-password-1', displayName: 'Admin',
          timezone: 'UTC', currency: 'INR');
      server = await shelf_io.serve(HomeOpsApp(config, db).call, '127.0.0.1', 0);
      base = 'http://${server.address.host}:${server.port}';
      final login = await call('POST', '/auth/login',
          body: {'email': 'admin@home.test', 'password': 'admin-password-1'});
      admin = login.$2['access_token'] as String;
      final hid = ((login.$2['memberships'] as List).first as Map)['id'];
      final invite = await call('POST', '/invites',
          token: admin, body: {'household_id': hid, 'email': 'sam@home.test', 'role': 'member'});
      final accepted = await call('POST', '/invites/accept',
          body: {'code': invite.$2['code'], 'display_name': 'Sam', 'password': 'password-12345'});
      member = accepted.$2['access_token'] as String;
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
      await state.delete(recursive: true);
      await requests.delete(recursive: true);
    });

    test('without the host scripts nothing fails', () async {
      final system = await call('GET', '/server/system', token: member);
      expect(system.$1, 200);
      expect(system.$2['installed'], false);
      expect(system.$2['drive'], isNull);
      final tasks = await call('GET', '/server/tasks', token: admin);
      expect(tasks.$2['installed'], false);
      expect(tasks.$2['processes'], isNull);
      expect(tasks.$2['services'], isEmpty);
    });

    test('a corrupt file counts as not installed', () async {
      report('system.json', '{"schema":');
      report('scan.json', '[1,2]');
      final r = await call('GET', '/server/system', token: admin);
      expect(r.$1, 200);
      expect(r.$2['installed'], false);
    });

    test('reports are served, and tasks only to admins', () async {
      report('system.json', {
        'schema': 1,
        'updated_at': '2026-01-01T00:00:00+00:00',
        'specs': {'cores': 2},
        'services': [{'name': 'web.service', 'state': 'failed', 'log': ['boom']}],
        'timers': <Object?>[],
        'cron': <Object?>[],
      });
      report('scan.json', {
        'schema': 1,
        'updated_at': '2026-01-01T00:00:00+00:00',
        'drive': {'total_bytes': 10, 'used_bytes': 5, 'categories': <Object?>[]},
        'advice': [{'key': 'swap', 'bytes': 1}],
        'cleanup': [{'id': 'logs', 'bytes': 2, 'items': <Object?>[]}],
      });
      final s = await call('GET', '/server/system', token: member);
      expect(s.$2['installed'], true);
      expect(s.$2['outdated'], false);
      expect(s.$2['specs'], {'cores': 2});
      expect(s.$2['drive']['scanned_at'], '2026-01-01T00:00:00+00:00');
      expect(s.$2['cleanup'].single['id'], 'logs');
      expect((await call('GET', '/server/tasks', token: member)).$1, 403);
      expect((await call('GET', '/server/tasks')).$1, 401);

      final sent = await call('POST', '/agent/samples', token: agentToken, body: {
        'hostname': 'test-host',
        'processes': [{'pid': 4, 'name': 'db', 'user': 'postgres', 'cpu_pct': 2.5, 'rss_bytes': 9}],
      });
      expect(sent.$1, 202);
      final t = await call('GET', '/server/tasks', token: admin);
      expect(t.$2['processes'].single['name'], 'db');
      expect(t.$2['services'].single['log'], ['boom']);
      final stored = await db.query('SELECT extra::text AS x FROM host_samples');
      expect(stored.single['x'], isNot(contains('processes')));
    });

    test('files from older scripts are flagged', () async {
      report('system.json', {'schema': 0, 'updated_at': 'x'});
      final r = await call('GET', '/server/system', token: admin);
      expect(r.$2['outdated'], true);
      expect(r.$2['specs'], isNull);
    });
    test('network: the server for everyone, the paired devices for admins', () async {
      // The system report is there but this one is not: older scripts.
      var r = await call('GET', '/server/network', token: member);
      expect(r.$1, 200);
      expect(r.$2['installed'], false);
      expect(r.$2['outdated'], true);
      expect(r.$2['server'], isNull);

      report('tailnet.json', {
        'schema': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'state': 'Running',
        'name': 'homelab-01',
        'dns_name': 'homelab-01.tail1234.ts.net',
        'ips': ['100.64.0.1'],
        'online': true,
        'version': '1.78.1',
        'key_expiry': '2027-06-01T00:00:00Z',
        'https': true,
        'health': <Object?>[],
        'offline_since': null,
        'secret_extra': 'must not be served',
        'peers': [
          {'name': 'pixel', 'ips': ['100.64.0.7'], 'online': true, 'connection': 'direct'},
          {'name': 'old-phone', 'ips': ['100.64.0.9'], 'online': false, 'connection': 'offline'},
        ],
      });
      r = await call('GET', '/server/network', token: member);
      expect(r.$2['installed'], true);
      expect(r.$2['stale'], false);
      expect(r.$2['server']['ips'], ['100.64.0.1']);
      expect(r.$2['server'].containsKey('secret_extra'), false);
      expect(r.$2['device_count'], 2);
      expect(r.$2['devices_online'], 1);
      expect(r.$2['devices'], isNull, reason: 'other people\'s devices are for admins');
      r = await call('GET', '/server/network', token: admin);
      expect((r.$2['devices'] as List).map((d) => d['name']), ['pixel', 'old-phone']);
      expect((await call('GET', '/server/network')).$1, 401);

      // The sidecar is not running: no server card, no devices.
      report('tailnet.json', {
        'schema': 1,
        'updated_at': '2020-01-01T00:00:00+00:00',
        'state': 'not running',
        'peers': <Object?>[],
      });
      r = await call('GET', '/server/network', token: admin);
      expect(r.$2['state'], 'not running');
      expect(r.$2['server'], isNull);
      expect(r.$2['stale'], true);
      // The sidecar is there but silent: no server card with empty fields.
      report('tailnet.json', {
        'schema': 1,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
        'state': 'unknown',
        'peers': <Object?>[],
      });
      r = await call('GET', '/server/network', token: admin);
      expect(r.$2['state'], 'unknown');
      expect(r.$2['server'], isNull);
      File('${state.path}/tailnet.json').deleteSync();
    });

    group('cleanup', () {
      Future<(int, Map<String, dynamic>)> clean(Object? actions,
              {String? token, bool confirm = true}) =>
          call('POST', '/server/cleanup',
              token: token ?? admin, body: {'actions': actions, if (confirm) 'confirm': true});

      Future<List<String>> asked() async => [
            for (final f in requests.listSync().whereType<File>()) f.readAsStringSync()
          ]..sort();

      setUp(() async {
        await db.query('TRUNCATE host_jobs');
        report('system.json', {'schema': 1, 'updated_at': 'x'});
        for (final f in requests.listSync()) {
          f.deleteSync(recursive: true);
        }
        Directory('${state.path}/results').createSync(recursive: true);
      });

      test('admins only, with confirmation and known actions', () async {
        expect((await clean(['logs'], token: member)).$1, 403);
        expect((await clean(['logs'], confirm: false)).$1, 422);
        expect((await clean(['rm -rf /'])).$1, 422);
        expect((await clean(['logs', 7])).$1, 422);
        expect((await clean([])).$1, 422);
        expect((await clean('logs')).$1, 422);
        expect(await asked(), isEmpty);
      });

      test('writes one request per action and tracks the answer', () async {
        final r = await clean(['logs', 'docker_leftovers', 'logs']);
        expect(r.$1, 202);
        final jobs = r.$2['jobs'] as List;
        expect(jobs.map((j) => j['action']), ['logs', 'docker_leftovers']);
        expect(await asked(), ['docker_leftovers', 'logs']);
        expect(requests.listSync().map((f) => f.uri.pathSegments.last).toSet(),
            jobs.map((j) => j['id']).toSet());
        final audit = await db.query("SELECT payload->>'action' AS a FROM audit_events WHERE entity='server_cleanup'");
        expect(audit.length, 2);

        // The runner answers one of them.
        final id = jobs.first['id'];
        File('${state.path}/results/$id.json').writeAsStringSync(
            jsonEncode({'id': id, 'status': 'succeeded', 'freed_bytes': 1234, 'detail': null}));
        final s = await call('GET', '/server/system', token: member);
        final byId = {for (final j in s.$2['jobs'] as List) j['id']: j};
        expect(byId[id]['status'], 'succeeded');
        expect(byId[id]['freed_bytes'], 1234);
        expect(byId[id]['actor'], 'Admin');
        expect(byId[jobs.last['id']]['status'], 'requested');
      });

      test('the same action cannot run twice at once', () async {
        expect((await clean(['logs'])).$1, 202);
        final again = await clean(['logs', 'packages']);
        expect(again.$1, 409);
        // The refused batch did not leave half of itself behind.
        expect(await asked(), ['logs']);
        expect((await clean(['packages'])).$1, 202);
      });

      test('a failed run can be retried, and silence counts as failure', () async {
        final first = (await clean(['logs'])).$2['jobs'][0]['id'];
        File('${state.path}/results/$first.json')
            .writeAsStringSync(jsonEncode({'status': 'failed', 'detail': 'journalctl failed'}));
        expect((await clean(['logs'])).$1, 202);
        final s = await call('GET', '/server/system', token: admin);
        expect((s.$2['jobs'] as List).map((j) => j['status']), ['requested', 'failed']);
        expect(s.$2['jobs'][1]['detail'], 'journalctl failed');

        await db.query("UPDATE host_jobs SET created_at = now() - interval '20 minutes' WHERE status='requested'");
        final later = await call('GET', '/server/system', token: admin);
        final details = [for (final j in later.$2['jobs'] as List) j['detail']];
        expect([for (final j in later.$2['jobs'] as List) j['status']], ['failed', 'failed']);
        expect(details, contains(contains('installer')));
      });

      test('without the scripts the answer is 503', () async {
        File('${state.path}/system.json').deleteSync();
        final r = await clean(['logs']);
        expect((r.$1, r.$2['code']), (503, 'host_script_missing'));
        report('system.json', {'schema': 1});
        await requests.delete(recursive: true);
        final gone = await clean(['logs']);
        expect((gone.$1, gone.$2['code']), (503, 'host_script_missing'));
        expect(await db.query("SELECT 1 FROM host_jobs WHERE status='requested'"), isEmpty);
        requests.createSync();
      });
    });
  });
}
