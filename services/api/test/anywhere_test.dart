import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/devices.dart';
import 'package:homeops_api/src/helpers.dart' show isoDate;
import 'package:homeops_api/src/host_health.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/usage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image/image.dart' as img;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

class FakeTailscale implements TailscaleClient {
  final keys = <String>[];
  final deleted = <String>[];
  bool failDelete = false;
  @override
  Future<TailnetKey> createPairingKey(Duration ttl) async {
    final id = 'k${keys.length + 1}';
    keys.add(id);
    return TailnetKey(id, 'tskey-auth-$id');
  }

  @override
  Future<void> deleteDevice(String nodeId) async {
    if (failDelete) throw StateError('tailscale down');
    deleted.add(nodeId);
  }
}

/// Phases 4-6: pairing, media library (incl. the visibility matrix), host
/// health and usage. Needs DATABASE_URL (disposable DB).
void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('anywhere/media/usage (real Postgres + HTTP)',
      skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base;
    late Directory media;
    late FakeTailscale ts;
    late String admin, m1, m2;
    late String hid;
    const agentToken = 'agent-test-token-0123456789';

    Future<http.Response> raw(String method, String path,
        {Object? json, List<int>? bytes, String? token, Map<String, String>? headers}) async {
      final req = http.Request(method, Uri.parse('$base$path'));
      req.headers.addAll({
        if (token != null) 'authorization': 'Bearer $token',
        if (json != null) 'content-type': 'application/json',
        ...?headers,
      });
      if (json != null) req.body = jsonEncode(json);
      if (bytes != null) req.bodyBytes = bytes;
      return http.Response.fromStream(await req.send());
    }

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token}) async {
      final r = await raw(method, path, json: body, token: token);
      return (r.statusCode, r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>);
    }

    Future<String> join(String email, String role) async {
      final inv = await call('POST', '/invites',
          token: admin, body: {'household_id': hid, 'email': email, 'role': role});
      expect(inv.$1, 201, reason: inv.$2.toString());
      final acc = await call('POST', '/invites/accept',
          body: {'code': inv.$2['code'], 'display_name': email.split('@').first, 'password': 'password-12345'});
      expect(acc.$1, 201, reason: acc.$2.toString());
      return acc.$2['access_token'] as String;
    }

    Uint8List png(int seed) {
      // Noise so the PNG is big enough to need several chunks.
      final rnd = Random(seed);
      final im = img.Image(width: 160, height: 100);
      for (final px in im) {
        px..r = rnd.nextInt(256)..g = rnd.nextInt(256)..b = rnd.nextInt(256);
      }
      return Uint8List.fromList(img.encodePng(im));
    }

    /// Full resumable upload; returns the media id.
    Future<String> upload(String token, Uint8List data,
        {String name = 'IMG_1.png', String mime = 'image/png', String? folder = 'Camera',
        String? visibility, DateTime? taken}) async {
      final sha = sha256.convert(data).toString();
      final start = await call('POST', '/media/uploads', token: token, body: {
        'sha256': sha,
        'size_bytes': data.length,
        'filename': name,
        'mime': mime,
        'taken_at': (taken ?? DateTime.utc(2026, 12, 19, 8)).toIso8601String(),
        'folder': folder,
        if (visibility != null) 'visibility': visibility,
      });
      if (start.$2['status'] == 'exists') return start.$2['id'] as String;
      expect(start.$1, anyOf(200, 201), reason: start.$2.toString());
      final uid = start.$2['upload_id'] as String;
      var offset = start.$2['offset'] as int;
      while (offset < data.length) {
        final end = (offset + 3000).clamp(0, data.length);
        final r = await raw('PATCH', '/media/uploads/$uid',
            bytes: data.sublist(offset, end), token: token, headers: {'upload-offset': '$offset'});
        expect(r.statusCode, 200, reason: r.body);
        offset = (jsonDecode(r.body) as Map)['offset'] as int;
      }
      final done = await call('POST', '/media/uploads/$uid/complete', token: token);
      expect(done.$1, 201, reason: done.$2.toString());
      return done.$2['id'] as String;
    }

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes, stock_movements,
          shopping_items, shopping_lists, grocery_items, bill_occurrences, bills, categories,
          invites, sessions, household_members, users, households, server_hosts CASCADE
      ''');
      media = await Directory.systemTemp.createTemp('homeops-media-');
      ts = FakeTailscale();
      final config = Config(
        databaseUrl: dbUrl,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        mediaDir: media.path,
        agentToken: agentToken,
        serverTailnetHost: 'homelab-01.tail1234.ts.net',
        serverLanUrl: 'https://homelab.local',
        serverCertFingerprint: 'ab:cd',
      );
      final auth = AuthService(db, config);
      await auth.bootstrapIfEmpty(
          email: 'admin@home.test', password: 'admin-password-1', displayName: 'Admin',
          timezone: 'UTC', currency: 'INR');
      server = await shelf_io.serve(HomeOpsApp(config, db, tailscale: ts).call, '127.0.0.1', 0);
      base = 'http://${server.address.host}:${server.port}';
      final login = await call('POST', '/auth/login',
          body: {'email': 'admin@home.test', 'password': 'admin-password-1'});
      admin = login.$2['access_token'] as String;
      hid = ((login.$2['memberships'] as List).first as Map)['id'] as String;
      m1 = await join('alice@home.test', 'member');
      m2 = await join('bob@home.test', 'member');
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
      await media.delete(recursive: true);
    });

    // ------------------------------------------------------------ devices
    group('pairing', () {
      test('connection info is available to any signed-in member', () async {
        final r = await call('GET', '/devices/connection', token: m1);
        expect(r.$1, 200);
        expect(r.$2.containsKey('tailnet_host'), isTrue);
        expect(r.$2.containsKey('lan_url'), isTrue);
        expect((await call('GET', '/devices/connection')).$1, 401);
      });

      test('pair once, device works, single-use, revoke kills the session', () async {
        final p = await call('POST', '/devices/pairing', token: m1, body: {});
        expect(p.$1, 201, reason: p.$2.toString());
        expect(p.$2['tailnet_enabled'], isTrue);
        final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(p.$2['qr_payload'] as String)))) as Map;
        expect(payload['preauth_key'], startsWith('tskey-auth-'));
        expect(payload['tailnet_host'], 'homelab-01.tail1234.ts.net');
        expect(payload['cert_fingerprint'], 'ab:cd');
        final code = payload['pairing_code'] as String;

        final paired = await call('POST', '/devices/pair',
            body: {'pairing_code': code, 'device_name': 'Pixel 8', 'platform': 'android', 'node_id': 'node-1'});
        expect(paired.$1, 201, reason: paired.$2.toString());
        final dev = paired.$2['device'] as Map;
        final devToken = paired.$2['access_token'] as String;
        final devRefresh = paired.$2['refresh_token'] as String;

        // The code cannot be reused.
        final again = await call('POST', '/devices/pair',
            body: {'pairing_code': code, 'device_name': 'X', 'platform': 'android'});
        expect(again.$1, 401);

        final mine = await call('GET', '/devices', token: devToken);
        expect(mine.$1, 200);
        expect((mine.$2['items'] as List).single['name'], 'Pixel 8');

        final rev = await call('DELETE', '/devices/${dev['id']}', token: m1);
        expect(rev.$1, 200);
        expect(rev.$2['tailnet_removed'], isTrue);
        expect(ts.deleted, contains('node-1'));
        expect((await call('GET', '/devices', token: m1)).$2['items'], isEmpty);
        final refresh = await call('POST', '/auth/refresh', body: {'refresh_token': devRefresh});
        expect(refresh.$1, 401);
      });

      test('expired and unknown codes are rejected; platform validated', () async {
        final p = await call('POST', '/devices/pairing', token: m1, body: {});
        final code = p.$2['pairing_code'] as String;
        await db.query("UPDATE pairing_codes SET expires_at = now() - interval '1 minute'");
        final exp = await call('POST', '/devices/pair',
            body: {'pairing_code': code, 'device_name': 'Old', 'platform': 'android'});
        expect(exp.$1, 401);
        final unknown = await call('POST', '/devices/pair',
            body: {'pairing_code': 'nope', 'device_name': 'Old', 'platform': 'android'});
        expect(unknown.$1, 401);
        final bad = await call('POST', '/devices/pair',
            body: {'pairing_code': code, 'device_name': 'Old', 'platform': 'toaster'});
        expect(bad.$1, 422);
      });

      test('nobody pairs as someone else; others cannot revoke your device', () async {
        final bob = (await call('GET', '/household/members', token: admin))
            .$2['items'].firstWhere((dynamic m) => (m['email'] as String).startsWith('bob'));
        // A pairing code signs its bearer in as that account, so not even an
        // admin may create one for another member.
        for (final token in [m1, admin]) {
          final denied = await call('POST', '/devices/pairing',
              token: token, body: {'user_id': bob['user_id'] ?? bob['id']});
          expect(denied.$1, 403);
        }
        final ok = await call('POST', '/devices/pairing', token: m2, body: {});
        expect(ok.$1, 201, reason: ok.$2.toString());
        final payload = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(ok.$2['qr_payload'] as String)))) as Map;
        final paired = await call('POST', '/devices/pair',
            body: {'pairing_code': payload['pairing_code'], 'device_name': 'Bob phone', 'platform': 'android'});
        final devId = (paired.$2['device'] as Map)['id'];
        // Alice cannot revoke Bob's device; the admin can.
        expect((await call('DELETE', '/devices/$devId', token: m1)).$1, 403);
        ts.failDelete = true;
        final byAdmin = await call('DELETE', '/devices/$devId', token: admin);
        ts.failDelete = false;
        expect(byAdmin.$1, 200);
        // A Tailscale outage must not block revocation.
        expect(byAdmin.$2['tailnet_removed'], isFalse);
      });
    });

    // -------------------------------------------------------------- media
    group('media', () {
      test('resumable upload, dedupe, range reads, thumbnail', () async {
        final data = png(1);
        final sha = sha256.convert(data).toString();
        final start = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': sha, 'size_bytes': data.length, 'filename': 'IMG 4821.png',
          'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z', 'folder': 'Camera',
        });
        expect(start.$1, 201);
        final uid = start.$2['upload_id'] as String;
        // first chunk, then the "app dies": a fresh create resumes at the offset
        final c1 = await raw('PATCH', '/media/uploads/$uid',
            bytes: data.sublist(0, 2000), token: m1, headers: {'upload-offset': '0'});
        expect(c1.statusCode, 200);
        final resume = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': sha, 'size_bytes': data.length, 'filename': 'IMG 4821.png',
          'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z', 'folder': 'Camera',
        });
        expect(resume.$2['status'], 'resumable');
        expect(resume.$2['offset'], 2000);
        // a wrong offset is refused and tells the client where to resume
        final wrong = await raw('PATCH', '/media/uploads/$uid',
            bytes: data.sublist(0, 10), token: m1, headers: {'upload-offset': '0'});
        expect(wrong.statusCode, 409);
        expect((jsonDecode(wrong.body) as Map)['details']['offset'], 2000);
        // completing early is refused
        expect((await call('POST', '/media/uploads/$uid/complete', token: m1)).$1, 409);
        // someone else cannot touch the upload
        expect((await raw('PATCH', '/media/uploads/$uid', bytes: [1], token: m2, headers: {'upload-offset': '2000'})).statusCode, 404);

        final rest = await raw('PATCH', '/media/uploads/$uid',
            bytes: data.sublist(2000), token: m1, headers: {'upload-offset': '2000'});
        expect(rest.statusCode, 200);
        final done = await call('POST', '/media/uploads/$uid/complete', token: m1);
        expect(done.$1, 201, reason: done.$2.toString());
        final id = done.$2['id'] as String;
        expect(done.$2['visibility'], 'shared');
        expect(done.$2['kind'], 'photo');

        // the same file is now skipped
        final dup = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': sha, 'size_bytes': data.length, 'filename': 'x.png',
          'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z',
        });
        expect(dup.$2['status'], 'exists');
        expect(dup.$2['id'], id);

        // original is byte-identical, ranges work
        final full = await raw('GET', '/media/$id/file', token: m2);
        expect(full.statusCode, 200);
        expect(full.bodyBytes, data);
        final part = await raw('GET', '/media/$id/file', token: m2, headers: {'range': 'bytes=10-19'});
        expect(part.statusCode, 206);
        expect(part.bodyBytes, data.sublist(10, 20));
        expect(part.headers['content-range'], 'bytes 10-19/${data.length}');
        final tail = await raw('GET', '/media/$id/file', token: m2, headers: {'range': 'bytes=-5'});
        expect(tail.bodyBytes, data.sublist(data.length - 5));
        expect((await raw('GET', '/media/$id/file', token: m2, headers: {'range': 'bytes=999999-'})).statusCode, 416);

        final thumb = await raw('GET', '/media/$id/thumb', token: m2);
        expect(thumb.statusCode, 200);
        expect(thumb.headers['content-type'], 'image/jpeg');
        final decoded = img.decodeJpg(thumb.bodyBytes)!;
        expect(decoded.width, 160, reason: 'small images are not upscaled');
      });

      test('a file whose bytes do not match its SHA-256 is rejected and cleaned up', () async {
        final data = png(2);
        final lie = sha256.convert(png(3)).toString();
        final start = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': lie, 'size_bytes': data.length, 'filename': 'bad.png',
          'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z',
        });
        final uid = start.$2['upload_id'] as String;
        await raw('PATCH', '/media/uploads/$uid', bytes: data, token: m1, headers: {'upload-offset': '0'});
        final done = await call('POST', '/media/uploads/$uid/complete', token: m1);
        expect(done.$1, 422);
        expect(done.$2['code'], 'checksum_mismatch');
        expect((await call('GET', '/media/uploads/$uid', token: m1)).$1, 404);
      });

      test('input validation: bad hash, non-media mime, oversized chunk', () async {
        final bad = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': 'xyz', 'size_bytes': 1, 'filename': 'a', 'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z'});
        expect(bad.$1, 422);
        final pdf = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': 'a' * 64, 'size_bytes': 1, 'filename': 'a.pdf', 'mime': 'application/pdf', 'taken_at': '2026-12-19T08:00:00Z'});
        expect(pdf.$1, 422);
        final start = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': 'b' * 64, 'size_bytes': 4, 'filename': 'a.png', 'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z'});
        final big = await raw('PATCH', '/media/uploads/${start.$2['upload_id']}',
            bytes: [1, 2, 3, 4, 5], token: m1, headers: {'upload-offset': '0'});
        expect(big.statusCode, 413);
        // unauthenticated access is refused everywhere
        expect((await call('GET', '/media')).$1, 401);
      });

      test('VISIBILITY MATRIX: a private item exists only for its owner (admin included)', () async {
        final data = png(10);
        final sha = sha256.convert(data).toString();
        final id = await upload(m1, data, name: 'secret.png', folder: 'Private', visibility: 'private');

        for (final entry in {'bob': m2, 'admin': admin}.entries) {
          final who = entry.key, t = entry.value;
          final list = await call('GET', '/media?limit=200', token: t);
          expect((list.$2['items'] as List).where((i) => i['id'] == id), isEmpty, reason: '$who list');
          expect((await call('GET', '/media/$id', token: t)).$1, 404, reason: '$who get');
          expect((await raw('GET', '/media/$id/file', token: t)).statusCode, 404, reason: '$who file');
          expect((await raw('GET', '/media/$id/thumb', token: t)).statusCode, 404, reason: '$who thumb');
          expect((await call('PATCH', '/media/$id', token: t, body: {'visibility': 'shared'})).$1, 404, reason: '$who patch');
          expect((await call('DELETE', '/media/$id', token: t)).$1, 404, reason: '$who delete');
          final folder = await call('GET', '/media?folder=Private', token: t);
          expect(folder.$2['items'], isEmpty, reason: '$who folder filter');
          final sum = await call('GET', '/media/summary', token: t);
          expect((sum.$2['folders'] as List).where((f) => f['folder'] == 'Private'), isEmpty, reason: '$who summary');
          final ver = await call('POST', '/media/verify', token: t, body: {'sha256': [sha]});
          expect(ver.$2['stored'], isEmpty, reason: '$who verify');
        }

        // the owner sees everything
        expect((await call('GET', '/media/$id', token: m1)).$1, 200);
        expect((await raw('GET', '/media/$id/file', token: m1)).bodyBytes, data);
        expect(((await call('POST', '/media/verify', token: m1, body: {'sha256': [sha]})).$2['stored'] as List), [sha]);

        // flipping to shared reveals it; flipping back hides it again
        expect((await call('PATCH', '/media/$id', token: m1, body: {'visibility': 'shared'})).$2['visibility'], 'shared');
        expect((await call('GET', '/media/$id', token: m2)).$1, 200);
        await call('PATCH', '/media/$id', token: m1, body: {'visibility': 'private'});
        expect((await call('GET', '/media/$id', token: m2)).$1, 404);
        // a non-owner who can see a shared item still cannot change it
        final shared = await upload(m1, png(11), name: 'shared.png');
        expect((await call('PATCH', '/media/$shared', token: m2, body: {'visibility': 'private'})).$1, 403);
      });

      test('verify only counts your own copies', () async {
        final data = png(20);
        final sha = sha256.convert(data).toString();
        await upload(m1, data, name: 'alice.png');
        // Bob can see Alice's shared photo but it proves nothing about his backup.
        final ver = await call('POST', '/media/verify', token: m2, body: {'sha256': [sha]});
        expect(ver.$2['stored'], isEmpty);
        final bad = await call('POST', '/media/verify', token: m2, body: {'sha256': ['nothex']});
        expect(bad.$1, 422);
      });

      test('default-private setting applies to new uploads', () async {
        expect((await call('GET', '/media/settings', token: m2)).$2['default_private'], isFalse);
        expect((await call('PATCH', '/media/settings', token: m2, body: {'default_private': true})).$1, 200);
        final id = await upload(m2, png(30), name: 'bobs.png');
        expect((await call('GET', '/media/$id', token: m2)).$2['visibility'], 'private');
        expect((await call('GET', '/media/$id', token: m1)).$1, 404);
        await call('PATCH', '/media/settings', token: m2, body: {'default_private': false});
        expect((await call('PATCH', '/media/settings', token: m2, body: {'default_private': 'yes'})).$1, 422);
      });

      test('listing is newest-first, keyset paged, filterable; deleted items vanish', () async {
        final ids = <String>[];
        for (var i = 0; i < 5; i++) {
          ids.add(await upload(m1, png(100 + i),
              name: 'p$i.png', folder: 'Paging', taken: DateTime.utc(2026, 11, 1 + i)));
        }
        final p1 = await call('GET', '/media?folder=Paging&limit=2', token: m2);
        final items1 = p1.$2['items'] as List;
        expect(items1.map((i) => i['id']), [ids[4], ids[3]]);
        expect(p1.$2['next_cursor'], isNotNull);
        final p2 = await call('GET', '/media?folder=Paging&limit=2&cursor=${p1.$2['next_cursor']}', token: m2);
        expect((p2.$2['items'] as List).map((i) => i['id']), [ids[2], ids[1]]);
        final p3 = await call('GET', '/media?folder=Paging&limit=2&cursor=${p2.$2['next_cursor']}', token: m2);
        expect((p3.$2['items'] as List).map((i) => i['id']), [ids[0]]);
        expect(p3.$2['next_cursor'], isNull);
        expect((await call('GET', '/media?cursor=garbage', token: m2)).$1, 400);

        final ranged = await call('GET', '/media?folder=Paging&from=2026-11-02T00:00:00Z&to=2026-11-04T00:00:00Z', token: m2);
        expect((ranged.$2['items'] as List).length, 2);

        expect((await call('DELETE', '/media/${ids[4]}', token: m2)).$1, 403);
        expect((await call('DELETE', '/media/${ids[4]}', token: m1)).$1, 200);
        expect((await call('GET', '/media/${ids[4]}', token: m1)).$1, 404);
        // deleting then backing up again restores it
        final again = await upload(m1, png(104), name: 'p4.png', folder: 'Paging', taken: DateTime.utc(2026, 11, 5));
        expect(again, ids[4]);
        expect((await call('GET', '/media/${ids[4]}', token: m1)).$1, 200);
      });

      test('expired abandoned uploads are purged', () async {
        final start = await call('POST', '/media/uploads', token: m1, body: {
          'sha256': 'c' * 64, 'size_bytes': 10, 'filename': 'a.png', 'mime': 'image/png', 'taken_at': '2026-12-19T08:00:00Z'});
        final uid = start.$2['upload_id'] as String;
        await db.query("UPDATE media_uploads SET expires_at = now() - interval '1 hour' WHERE id=@i::uuid", {'i': uid});
        final app = HomeOpsApp(
            Config(databaseUrl: dbUrl!, jwtSecret: 'integration-test-secret-0123456789', mediaDir: media.path), db);
        expect(await app.media.purgeExpiredUploads(), greaterThanOrEqualTo(1));
        expect((await call('GET', '/media/uploads/$uid', token: m1)).$1, 404);
      });
    });

    // ---------------------------------------------------- host health
    group('host health', () {
      Map<String, Object?> sample() => {
            'hostname': 'homelab-01',
            'cpu_pct': 18.4,
            'mem_used_bytes': 5 * 1024 * 1024 * 1024,
            'mem_total_bytes': 16 * 1024 * 1024 * 1024,
            'load1': 0.42, 'load5': 0.51, 'load15': 0.48,
            'temp_c': 54.0,
            'battery': {
              'capacity_pct': 80, 'status': 'Not charging', 'cycles': 312, 'power_w': 11.2,
              'energy_full_wh': 41.8, 'energy_design_wh': 48.0
            },
            'disks': [{'mount': '/', 'used_bytes': 212, 'total_bytes': 480}],
            'net_rx_bytes': 1000, 'net_tx_bytes': 500,
          };

      test('agent token is required and compared strictly', () async {
        for (final h in [{'authorization': 'Bearer wrong'}, {'authorization': 'Bearer $agentToken-x'}, {'authorization': agentToken}]) {
          final r = await raw('POST', '/agent/samples', json: sample(), headers: h);
          expect(r.statusCode, 401, reason: '$h');
        }
        final noToken = await raw('POST', '/agent/samples', json: sample());
        expect(noToken.statusCode, 401);
        final userToken = await raw('POST', '/agent/samples', json: sample(), token: admin);
        expect(userToken.statusCode, 401, reason: 'a user session is not an agent token');
      });

      test('ingest → health shows latest sample, battery health and series', () async {
        final ok = await raw('POST', '/agent/samples', json: sample(), token: agentToken);
        expect(ok.statusCode, 202, reason: ok.body);
        final h = await call('GET', '/server/health', token: m2);
        expect(h.$1, 200);
        final latest = h.$2['latest'] as Map;
        expect(latest['stale'], isFalse);
        expect(latest['cpu_pct'], closeTo(18.4, 0.01));
        expect(latest['mem_pct'], closeTo(31.3, 0.1));
        expect((latest['battery'] as Map)['health_pct'], 87.1);
        expect((latest['battery'] as Map)['cycles'], 312);
        expect((h.$2['series'] as List), isNotEmpty);
        expect((h.$2['host'] as Map)['hostname'], 'homelab-01');
        expect((await call('GET', '/server/health')).$1, 401);
      });

      test('stale detection and roll-up', () async {
        await db.query("UPDATE host_samples SET ts = ts - interval '10 minutes'");
        final h = await call('GET', '/server/health', token: admin);
        expect((h.$2['latest'] as Map)['stale'], isTrue);
        await db.query("UPDATE host_samples SET ts = ts - interval '3 hours'");
        await rollupHostSamples(db);
        final hourly = await db.query("SELECT count(*) AS n FROM host_samples WHERE resolution='hour'");
        expect(hourly.first['n'], greaterThanOrEqualTo(1));
        await db.query("UPDATE host_samples SET ts = ts - interval '8 days' WHERE resolution='raw'");
        await rollupHostSamples(db);
        final raw0 = await db.query("SELECT count(*) AS n FROM host_samples WHERE resolution='raw'");
        expect(raw0.first['n'], 0);
      });
    });

    // ------------------------------------------------------------ usage
    group('usage', () {
      late Map<String, dynamic> byKey;

      Future<void> loadMetrics() async {
        final l = await call('GET', '/usage/metrics', token: m1);
        expect(l.$1, 200, reason: l.$2.toString());
        byKey = {for (final m in l.$2['items'] as List) m['key'] as String: m};
      }

      test('built-in metrics exist for every household', () async {
        await loadMetrics();
        expect(byKey.keys, containsAll(['electricity', 'internet', 'storage', 'bills']));
        expect(byKey['electricity']['unit'], 'kWh');
        expect(byKey['electricity']['configured'], isFalse, reason: 'no plug yet');
        expect(byKey['bills']['unit'], 'INR');
      });

      test('real kWh from a smart plug: configure, poll, series, reset handling', () async {
        await loadMetrics();
        final id = byKey['electricity']['id'] as String;
        expect((await call('PATCH', '/usage/metrics/$id', token: m1, body: {'cycle_day': 5})).$1, 403);
        final bad = await call('PATCH', '/usage/metrics/$id', token: admin,
            body: {'plug_kind': 'shelly', 'plug_url': 'file:///etc/passwd'});
        expect(bad.$1, 422);
        final set = await call('PATCH', '/usage/metrics/$id', token: admin,
            body: {'plug_kind': 'shelly', 'plug_url': 'http://192.168.1.50', 'cycle_day': 1,
                   'history_months': 6, 'alert_threshold': 100});
        expect(set.$1, 200, reason: set.$2.toString());
        expect(set.$2['configured'], isTrue);

        // poll with a fake plug: counter in Wh, then more later in the cycle
        final now = DateTime.now().toUtc();
        final cycleStart = cycleStartFor(now, 1);
        var wh = 10000.0;
        final client = MockClient((r) async => http.Response(jsonEncode({'aenergy': {'total': wh}}), 200));
        expect(await pollPlugs(db, client: client, now: cycleStart.add(const Duration(hours: 1))), 1);
        wh = 70000;
        await pollPlugs(db, client: client, now: cycleStart.add(const Duration(hours: 2)));
        // device reboot: counter restarts at 5 kWh
        wh = 5000;
        await pollPlugs(db, client: client, now: cycleStart.add(const Duration(hours: 3)));
        // a plug that is offline stores nothing
        final offline = MockClient((r) async => throw http.ClientException('unreachable'));
        expect(await pollPlugs(db, client: offline, now: cycleStart.add(const Duration(hours: 4))), 0);

        final s = await call('GET', '/usage/metrics/$id/series?months=6', token: m2);
        expect(s.$1, 200, reason: s.$2.toString());
        final cur = s.$2['current'] as Map;
        expect(cur['value'], closeTo(65.0, 0.001), reason: '60 kWh + 5 kWh after reset, never negative');
        expect((s.$2['periods'] as List).length, 6);
        final last = (s.$2['periods'] as List).last as Map;
        expect(last['current'], isTrue);
        expect(last['estimated'], isTrue, reason: 'a reset happened in this cycle');
        expect(last['start'], isoDate(cycleStart));
        expect(cur['over_threshold'], isA<bool>());
      });

      test('custom manual metric: create, readings per cycle, delete; built-ins are protected', () async {
        final create = await call('POST', '/usage/metrics', token: admin,
            body: {'name': 'Water', 'unit': 'm³', 'source': 'manual'});
        expect(create.$1, 201, reason: create.$2.toString());
        final id = create.$2['id'] as String;
        expect((await call('POST', '/usage/metrics', token: m1, body: {'name': 'Gas', 'unit': 'm³'})).$1, 403);
        final now = DateTime.now().toUtc();
        final today = isoDate(now);
        expect((await call('POST', '/usage/metrics/$id/readings', token: m1, body: {'date': today, 'value': 12.5})).$1, 201);
        // a second reading in the same cycle replaces the first
        await call('POST', '/usage/metrics/$id/readings', token: m1, body: {'date': today, 'value': 14});
        expect((await call('POST', '/usage/metrics/$id/readings', token: m1, body: {'date': today, 'value': -1})).$1, 422);
        final s = await call('GET', '/usage/metrics/$id/series?months=6', token: m2);
        expect((s.$2['current'] as Map)['value'], 14);
        final nm = await call('POST', '/usage/metrics', token: admin, body: {'name': 'Plug', 'unit': 'kWh', 'source': 'plug'});
        expect(nm.$1, 422, reason: 'a plug metric needs a plug address');

        await loadMetrics();
        expect((await call('POST', '/usage/metrics/${byKey['bills']['id']}/readings', token: m1,
            body: {'date': today, 'value': 1})).$1, 422);
        expect((await call('DELETE', '/usage/metrics/${byKey['bills']['id']}', token: admin)).$1, 422);
        expect((await call('DELETE', '/usage/metrics/$id', token: admin)).$1, 200);
      });

      test('customization is validated', () async {
        await loadMetrics();
        final id = byKey['internet']['id'] as String;
        for (final body in [
          {'cycle_day': 31}, {'cycle_day': 0}, {'history_months': 9}, {'alert_threshold': -4},
        ]) {
          expect((await call('PATCH', '/usage/metrics/$id', token: admin, body: body)).$1, 422, reason: '$body');
        }
        final ok = await call('PATCH', '/usage/metrics/$id', token: admin,
            body: {'cycle_day': 5, 'history_months': 12, 'alert_threshold': null});
        expect(ok.$1, 200);
        expect(ok.$2['cycle_day'], 5);
        expect(ok.$2['history_months'], 12);
        expect((await call('GET', '/usage/metrics/$id/series', token: m1)).$2['periods'], hasLength(12));
      });

      test('internet metric is fed by agent samples; storage by uploads; bills by bills', () async {
        await loadMetrics();
        final internet = byKey['internet']['id'] as String;
        final a = await raw('POST', '/agent/samples', json: {'hostname': 'homelab-01', 'net_rx_bytes': 2000000000, 'net_tx_bytes': 1000000000}, token: agentToken);
        expect(a.statusCode, 202);
        // Counters are stored once a minute; age the first one instead of waiting.
        await db.query("UPDATE usage_counters SET ts = ts - interval '2 minutes'");
        await raw('POST', '/agent/samples', json: {'hostname': 'homelab-01', 'net_rx_bytes': 5000000000, 'net_tx_bytes': 2000000000}, token: agentToken);
        final s = await call('GET', '/usage/metrics/$internet/series?months=6', token: m1);
        expect((s.$2['current'] as Map)['value'], closeTo(4.0, 0.001), reason: '(5+2)-(2+1) GB');

        final storage = byKey['storage']['id'] as String;
        final st = await call('GET', '/usage/metrics/$storage/series?months=6', token: m1);
        expect((st.$2['current'] as Map)['value'], greaterThan(0), reason: 'photos uploaded this cycle');

        final bills = byKey['bills']['id'] as String;
        final bs = await call('GET', '/usage/metrics/$bills/series?months=6', token: m1);
        expect(bs.$1, 200);
        expect((bs.$2['periods'] as List).length, 6);
      });
    });
  });
}
