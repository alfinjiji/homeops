import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// Server → Updates. Needs DATABASE_URL (disposable DB).
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('server update (real Postgres + HTTP)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late Directory state, requests, updates;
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
      updates = await Directory.systemTemp.createTemp('homeops-updates-');
      final config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        agentToken: agentToken,
        hostStateDir: state.path,
        hostRequestsDir: requests.path,
        hostUpdateRequestsDir: updates.path,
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
      await updates.delete(recursive: true);
    });


    void clear() {
      for (final f in state.listSync()) {
        if (f is File) f.deleteSync();
      }
      for (final f in updates.listSync()) {
        f.deleteSync();
      }
    }

    test('nothing is installed yet: reads fine, requests say so', () async {
      clear();
      final r = await call('GET', '/server/update', token: admin);
      expect(r.$1, 200);
      expect(r.$2['installed'], false);
      expect(r.$2['check'], isNull);
      expect(r.$2['history'], isEmpty);
      final p = await call('POST', '/server/update', token: admin, body: {'action': 'check'});
      expect(p.$1, 503);
      expect(updates.listSync(), isEmpty);
    });

    test('members cannot read or ask', () async {
      report('update-helper.json', {'schema': 1, 'branch': 'main'});
      expect((await call('GET', '/server/update', token: member)).$1, 403);
      final p = await call('POST', '/server/update', token: member, body: {'action': 'check'});
      expect(p.$1, 403);
      expect(updates.listSync(), isEmpty);
    });

    test('serves the check, the run and the history', () async {
      report('update-helper.json', {'schema': 1, 'branch': 'main'});
      report('update-check.json', {'behind': 2, 'latest': {'version': '1.1.0+2'}});
      report('update-status.json', {'id': 'x', 'state': 'succeeded', 'steps': <Object?>[]});
      report('update-history.json', [
        {'id': 'x', 'state': 'succeeded'},
        'junk',
      ]);
      final r = await call('GET', '/server/update', token: admin);
      expect(r.$2['installed'], true);
      expect(r.$2['branch'], 'main');
      expect((r.$2['check'] as Map)['behind'], 2);
      expect((r.$2['status'] as Map)['state'], 'succeeded');
      expect(r.$2['history'], hasLength(1));
    });

    test('a request writes only the action name, under a uuid', () async {
      report('update-helper.json', {'schema': 1});
      report('update-status.json', {'id': 'x', 'state': 'succeeded'});
      final p = await call('POST', '/server/update', token: admin, body: {'action': 'check'});
      expect(p.$1, 202);
      final files = updates.listSync().whereType<File>().toList();
      expect(files, hasLength(1));
      expect(files.single.uri.pathSegments.last, p.$2['id']);
      expect(files.single.readAsStringSync(), 'check');
      expect(RegExp(r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')
          .hasMatch(p.$2['id'] as String), isTrue);
    });

    test('apply and rollback need confirmation; unknown actions are refused', () async {
      for (final f in updates.listSync()) {
        f.deleteSync();
      }
      for (final action in ['apply', 'rollback']) {
        final r = await call('POST', '/server/update', token: admin, body: {'action': action});
        expect(r.$1, 422, reason: action);
      }
      for (final bad in ['rm -rf /', '', null, 5]) {
        final r = await call('POST', '/server/update',
            token: admin, body: {'action': bad, 'confirm': true});
        expect(r.$1, 422, reason: '$bad');
      }
      expect(updates.listSync(), isEmpty);
      final ok = await call('POST', '/server/update',
          token: admin, body: {'action': 'apply', 'confirm': true});
      expect(ok.$1, 202);
    });

    test('a second run is refused while one is running, unless it is long overdue', () async {
      report('update-status.json', {
        'id': 'x', 'state': 'running', 'started_at': DateTime.now().toUtc().toIso8601String(),
      });
      for (final f in updates.listSync()) {
        f.deleteSync();
      }
      final busy = await call('POST', '/server/update',
          token: admin, body: {'action': 'apply', 'confirm': true});
      expect(busy.$1, 409);
      expect(updates.listSync(), isEmpty);

      report('update-status.json', {
        'id': 'x', 'state': 'running',
        'started_at': DateTime.now().toUtc().subtract(const Duration(hours: 9)).toIso8601String(),
      });
      final read = await call('GET', '/server/update', token: admin);
      expect((read.$2['status'] as Map)['state'], 'failed');
      final again = await call('POST', '/server/update',
          token: admin, body: {'action': 'apply', 'confirm': true});
      expect(again.$1, 202);
    });
  });
}
