import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

/// External storage pool. A temporary folder stands in for the drives: the
/// marker files decide what is "mounted", so no mergerfs is needed. Needs
/// DATABASE_URL (disposable DB).
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('external storage (real Postgres + HTTP)', skip: dbUrl == null ? 'DATABASE_URL not set' : false,
      () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late Directory root;
    late String admin, member, hid;

    File marker(String path) => File('${root.path}/$path');
    void mount({bool disk1 = true, bool disk2 = true, bool pool = true}) {
      for (final (path, on) in [
        ('disk1/homeops/.disk-disk1', disk1),
        ('disk2/homeops/.disk-disk2', disk2),
        ('pool/.pool', pool),
      ]) {
        final f = marker(path);
        if (on) {
          f.createSync(recursive: true);
        } else if (f.existsSync()) {
          f.deleteSync();
        }
      }
    }

    /// What mergerfs would show: the file also sits on one drive's branch.
    void placeOn(String disk, String poolPath) {
      final rel = poolPath.substring('${root.path}/pool/'.length);
      final target = File('${root.path}/$disk/homeops/$rel')..createSync(recursive: true);
      File(poolPath).copySync(target.path);
    }

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Object? body, List<int>? bytes, String? token, Map<String, String>? headers}) async {
      final req = http.Request(method, Uri.parse('$base$path'));
      req.headers.addAll({
        if (token != null) 'authorization': 'Bearer $token',
        if (body != null) 'content-type': 'application/json',
        ...?headers,
      });
      if (body != null) req.body = jsonEncode(body);
      if (bytes != null) req.bodyBytes = bytes;
      final r = await http.Response.fromStream(await req.send());
      return (r.statusCode, r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>);
    }

    Future<(int, Map<String, dynamic>)> start(String token, List<int> data, {String name = 'a.jpg', String visibility = 'shared'}) =>
        call('POST', '/media/uploads', token: token, body: {
          'sha256': sha256.convert(data).toString(),
          'size_bytes': data.length,
          'filename': name,
          'mime': 'image/jpeg',
          'taken_at': '2026-12-01T10:00:00Z',
          'visibility': visibility,
        });

    Future<String> upload(String token, List<int> data, {String name = 'a.jpg', String visibility = 'shared'}) async {
      final s = await start(token, data, name: name, visibility: visibility);
      expect(s.$1, anyOf(200, 201), reason: '${s.$2}');
      if (s.$2['status'] == 'exists') return s.$2['id'] as String;
      final id = s.$2['upload_id'];
      final p = await call('PATCH', '/media/uploads/$id', token: token, bytes: data, headers: {'upload-offset': '0'});
      expect(p.$1, 200, reason: '${p.$2}');
      final c = await call('POST', '/media/uploads/$id/complete', token: token);
      expect(c.$1, 201, reason: '${c.$2}');
      return c.$2['id'] as String;
    }

    Future<String> pathOf(String id) async => (await db.queryOne(
        'SELECT storage_path FROM media_items WHERE id=@i::uuid', {'i': id}))!['storage_path'] as String;

    Future<List<Map>> files(String token, [String query = '']) async {
      final r = await call('GET', '/storage/files$query', token: token);
      expect(r.$1, 200, reason: '${r.$2}');
      return (r.$2['items'] as List).cast<Map>();
    }

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
    });

    tearDownAll(() async => db.close());

    setUp(() async {
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes, stock_movements,
          shopping_items, shopping_lists, grocery_items, receipt_files, bill_occurrences, bills,
          categories, invites, sessions, household_members, users, households, server_hosts CASCADE
      ''');
      root = await Directory.systemTemp.createTemp('homeops-storage-');
      mount();
      final config = Config(
        databaseUrl: dbUrl!,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        dockerApiUrl: 'none',
        mediaDir: '${root.path}/pool/media',
        receiptsDir: '${root.path}/pool/receipts',
        storageRoot: root.path,
      );
      await AuthService(db, config).bootstrapIfEmpty(
          email: 'admin@home.test', password: 'admin-password-1', displayName: 'Admin',
          timezone: 'UTC', currency: 'INR');
      Future<String> df(String path) async {
        final size = path.contains('disk1') ? 1000 : 3000;
        return 'Filesystem 1B-blocks Used Available Capacity Mounted\n'
            '/dev/sdx1 $size 100 ${size - 100} 10% $path\n';
      }

      server = await shelf_io.serve(HomeOpsApp(config, db, df: df).call, '127.0.0.1', 0);
      base = 'http://${server.address.host}:${server.port}';
      final login = await call('POST', '/auth/login',
          body: {'email': 'admin@home.test', 'password': 'admin-password-1'});
      admin = login.$2['access_token'] as String;
      hid = ((login.$2['memberships'] as List).first as Map)['id'] as String;
      final inv = await call('POST', '/invites',
          token: admin, body: {'household_id': hid, 'email': 'b@home.test', 'role': 'member'});
      final acc = await call('POST', '/invites/accept',
          body: {'code': inv.$2['code'], 'display_name': 'Bo', 'password': 'password-12345'});
      member = acc.$2['access_token'] as String;
    });

    tearDown(() async {
      await server.close(force: true);
      await root.delete(recursive: true);
    });

    test('status reports ok, degraded and offline without measuring a missing drive', () async {
      var r = (await call('GET', '/storage', token: member)).$2;
      expect([r['configured'], r['status'], r['total_bytes'], r['used_bytes']], [true, 'ok', 4000, 200]);

      mount(disk1: false);
      r = (await call('GET', '/storage', token: member)).$2;
      expect([r['status'], r['total_bytes']], ['degraded', 3000]);
      expect((r['disks'] as List).first, {'id': 'disk1', 'online': false, 'total_bytes': null, 'used_bytes': null});

      mount(pool: false);
      expect((await call('GET', '/storage', token: member)).$2['status'], 'offline');
      expect((await call('GET', '/storage')).$1, 401);
    });

    test('offline pool refuses every upload step and writes nothing', () async {
      final data = [1, 2, 3, 4];
      final s = await start(member, data);
      final id = s.$2['upload_id'];
      mount(pool: false);
      List<String> tree() =>
          [for (final e in root.listSync(recursive: true)) if (e is File) '${e.path}:${e.lengthSync()}']..sort();
      final before = tree();

      expect((await start(member, [9, 9])).$2['code'], 'storage_offline');
      final p = await call('PATCH', '/media/uploads/$id', token: member, bytes: data, headers: {'upload-offset': '0'});
      expect([p.$1, p.$2['code']], [503, 'storage_offline']);
      expect((await call('POST', '/media/uploads/$id/complete', token: member)).$1, 503);
      expect(tree(), before);
    });

    test('one missing drive keeps accepting uploads', () async {
      mount(disk1: false);
      await upload(member, [5, 5, 5]);
    });

    test('a partial file lost with its drive restarts from zero', () async {
      final data = [1, 2, 3, 4, 5, 6];
      final s = await start(member, data);
      final id = s.$2['upload_id'];
      await call('PATCH', '/media/uploads/$id', token: member, bytes: data.sublist(0, 3), headers: {'upload-offset': '0'});
      File('${root.path}/pool/media/uploads/$id.part').deleteSync();

      final again = await start(member, data);
      expect([again.$2['status'], again.$2['offset']], ['resumable', 0]);
    });

    test('unreadable files are not reported as stored', () async {
      final data = [7, 7, 7];
      final sha = sha256.convert(data).toString();
      final path = await pathOf(await upload(member, data));
      Future<List> stored() async =>
          (await call('POST', '/media/verify', token: member, body: {'sha256': [sha]})).$2['stored'] as List;
      expect(await stored(), [sha]);

      final hidden = File(path).renameSync('$path.away');
      expect(await stored(), isEmpty);
      mount(disk1: false);
      expect((await start(member, data)).$2['code'], 'storage_offline', reason: 'it may be on the missing drive');
      mount();
      expect((await start(member, data)).$2['status'], 'created', reason: 'really gone: accept again');
      hidden.deleteSync();
    });

    test('two members with the same bytes share one file but keep their own entry', () async {
      final data = [3, 1, 4, 1, 5];
      final mine = await upload(member, data, name: 'mine.jpg', visibility: 'private');
      final other = await start(admin, data, name: 'other.jpg');
      expect(other.$2['status'], 'created', reason: 'a hash alone must not reveal a private file');
      final theirs = await upload(admin, data, name: 'other.jpg');

      expect(await pathOf(theirs), await pathOf(mine));
      final onDisk = Directory('${root.path}/pool/media/library').listSync(recursive: true).whereType<File>();
      expect(onDisk, hasLength(1));
      expect([for (final f in await files(admin)) f['name']], ['other.jpg']);
      expect((await files(member)).length, 2);

      final usage = (await call('GET', '/storage/usage', token: member)).$2;
      final photo = (usage['by_type'] as List).cast<Map>().firstWhere((t) => t['type'] == 'photo');
      expect([photo['count'], photo['bytes']], [1, 5], reason: 'bytes on disk, counted once');
      final rest = (usage['by_type'] as List).cast<Map>().firstWhere((t) => t['type'] == 'other');
      expect(rest['bytes'], 200 - 5);
      expect([for (final m in usage['by_member'] as List) (m as Map)['bytes']], [5, 5]);
    });

    test('receipts are stored in the pool, listed by drive, and refused offline', () async {
      final bill = (await call('POST', '/bills', token: admin, body: {
        'household_id': hid,
        'name': 'Water',
        'interval_months': 1,
        'anchor_day': 1,
        'expected_amount_cents': 100,
        'currency': 'INR',
      })).$2;
      final path = '/bills/${bill['id']}/occurrences/${(bill['next_occurrence'] as Map)['id']}/receipts';
      final body = {
        'filename': 'r.png',
        'content_type': 'image/png',
        'content_base64': base64Encode([137, 80, 78, 71, 13, 10, 26, 10, 1]),
      };
      expect((await call('POST', path, token: admin, body: body)).$1, 201);
      final stored = Directory('${root.path}/pool/receipts').listSync(recursive: true).whereType<File>().single;
      placeOn('disk2', stored.path);
      expect((await files(member, '?type=receipt&disk=disk2')).single['name'], 'r.png');

      mount(pool: false);
      final refused = await call('POST', path, token: admin, body: body);
      expect([refused.$1, refused.$2['code']], [503, 'storage_offline']);
    });

    test('files name their drive, filter by it, page, and keep backups for admins', () async {
      final a = await upload(member, [1], name: 'one.jpg');
      final b = await upload(member, [2, 2], name: 'two.jpg');
      final c = await upload(member, [3, 3, 3], name: 'three.jpg');
      placeOn('disk1', await pathOf(a));
      placeOn('disk2', await pathOf(b));
      placeOn('disk2', await pathOf(c));
      File('${root.path}/pool/db-backups/homeops-1.dump')
        ..createSync(recursive: true)
        ..writeAsStringSync('dump')
        ..setLastModifiedSync(DateTime.utc(2020));

      expect([for (final f in await files(member, '?disk=disk2')) f['name']], ['three.jpg', 'two.jpg']);
      expect((await files(member, '?disk=disk1')).single['disk_id'], 'disk1');
      expect((await files(member, '?type=backup')), isEmpty);
      expect((await files(admin, '?type=backup')).single['name'], 'homeops-1.dump');

      final seen = <String>[];
      var cursor = '';
      do {
        final r = (await call('GET', '/storage/files?limit=1$cursor', token: admin)).$2;
        seen.addAll([for (final f in r['items'] as List) (f as Map)['name'] as String]);
        cursor = r['next_cursor'] == null ? '' : '&cursor=${r['next_cursor']}';
      } while (cursor.isNotEmpty && seen.length < 10);
      expect(seen, ['three.jpg', 'two.jpg', 'one.jpg', 'homeops-1.dump']);

      expect((await call('GET', '/storage/files?disk=disk9', token: member)).$1, 400);
      expect((await call('GET', '/storage/files?cursor=nope', token: member)).$1, 400);
    });
  });
}
