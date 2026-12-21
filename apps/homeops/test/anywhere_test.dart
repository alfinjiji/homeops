import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/devices_section.dart';
import 'package:homeops/features/gallery_screen.dart';
import 'package:homeops/features/health_view.dart';
import 'package:homeops/features/more_screen.dart';
import 'package:homeops/features/sync_screen.dart';
import 'package:homeops/features/usage_view.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models_media.dart';
import 'package:homeops/src/nav.dart';
import 'package:homeops/src/sync/device_conditions.dart';
import 'package:homeops/src/sync/local_media.dart';
import 'package:homeops/src/sync/net_bridge.dart';
import 'package:homeops/src/sync/sync_controller.dart';
import 'package:homeops/src/sync/sync_engine.dart';
import 'package:homeops/src/sync/sync_models.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

// ---------------------------------------------------------------- fakes

class MemSource implements LocalMediaSource {
  final Map<String, List<int>> files = {};
  final Map<String, DateTime> times = {};
  final List<String> deleted = [];

  void put(String path, List<int> bytes) {
    files[path] = bytes;
    times[path] = DateTime.utc(2026, 5, 1);
  }

  LocalMedia _m(String path) => LocalMedia(
        path: path,
        name: path.split('/').last,
        mime: 'image/jpeg',
        size: files[path]!.length,
        takenAt: times[path]!,
        folder: 'Camera',
      );

  @override
  Future<List<LocalMedia>> scan(String folderPath) async =>
      [for (final p in files.keys) if (p.startsWith(folderPath)) _m(p)];

  @override
  Stream<List<int>> open(LocalMedia m, {int start = 0}) =>
      Stream.value(files[m.path]!.sublist(start));

  @override
  Future<bool> delete(LocalMedia m) async {
    files.remove(m.path);
    deleted.add(m.path);
    return true;
  }
}

/// In-memory server for the upload protocol.
class FakeMediaApi extends ApiClient {
  final Map<String, List<int>> received = {}; // upload id -> bytes
  final Set<String> stored = {}; // sha256 held by the server
  bool storageOffline = false;
  final List<String> calls = [];
  int chunkSize = 4;
  int failChunkAfter = -1; // throw a network error after N chunks
  int chunksSent = 0;
  bool reachable = true;
  List<MediaItem> library = [];
  final Map<String, String> visibility = {};

  FakeMediaApi() : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore());

  @override
  Future<void> ping() async {
    if (!reachable) throw ApiNetworkException('down');
  }

  @override
  Future<UploadTicket> startUpload({
    required String sha256,
    required int sizeBytes,
    required String filename,
    required String mime,
    required DateTime takenAt,
    String? folder,
    String? visibility,
    String? deviceId,
  }) async {
    calls.add('start $filename');
    if (storageOffline) {
      throw const ApiException(503, 'storage_offline', 'external storage is not available');
    }
    if (stored.contains(sha256)) return const UploadTicket('exists', null, 'm1', 0, 4);
    final id = 'u-$sha256';
    final have = received[id];
    return UploadTicket(have == null ? 'created' : 'resumable', id, null, have?.length ?? 0, chunkSize);
  }

  @override
  Future<int> appendChunk(String uploadId, int offset, List<int> bytes) async {
    if (failChunkAfter >= 0 && chunksSent >= failChunkAfter) {
      throw ApiNetworkException('lost');
    }
    chunksSent++;
    final buf = received.putIfAbsent(uploadId, () => []);
    if (offset != buf.length) return buf.length;
    buf.addAll(bytes);
    return buf.length;
  }

  @override
  Future<MediaItem> completeUpload(String uploadId) async {
    final sha = sha256Hex(received[uploadId]!);
    stored.add(sha);
    calls.add('complete');
    return MediaItem(
      id: 'm-$sha',
      ownerId: 'u1',
      filename: 'x',
      mime: 'image/jpeg',
      kind: 'photo',
      sizeBytes: received[uploadId]!.length,
      takenAt: DateTime.utc(2026),
      visibility: 'shared',
    );
  }

  @override
  Future<Set<String>> verifyMedia(List<String> hashes) async => hashes.where(stored.contains).toSet();

  @override
  Future<MediaPage> getMediaPage(
          {String? cursor, String? folder, String? kind, bool mine = false, int limit = 60}) async =>
      MediaPage(library, null);

  @override
  Future<MediaSummary> getMediaSummary() async =>
      MediaSummary(library.length, 4096, [(folder: 'Camera', count: library.length)]);

  @override
  Future<Uint8List> getMediaBytes(String id, {bool thumb = false}) async =>
      throw ApiException(404, 'not_found', 'no thumbnail in tests');

  @override
  Future<MediaItem> setMediaVisibility(String id, String v) async {
    calls.add('visibility $id $v');
    return library.firstWhere((m) => m.id == id).copyWith(visibility: v);
  }

  @override
  Future<bool> getMediaDefaultPrivate() async => false;
}

String sha256Hex(List<int> b) => sha256.convert(b).toString();

class FakeConditions implements DeviceConditions {
  NetworkKind network;
  bool charging;
  FakeConditions({this.network = NetworkKind.wifi, this.charging = true});
  final _ctl = StreamController<void>.broadcast();
  @override
  Future<DeviceState> read() async => DeviceState(network, charging);
  @override
  Stream<void> get changes => _ctl.stream;
}

class FakeBridge implements NetBridge {
  final NetEndpoint? endpoint;
  String? lastAuthKey;
  int starts = 0;
  FakeBridge(this.endpoint);
  @override
  bool get available => endpoint != null;
  @override
  Future<NetEndpoint?> start({required String tailnetHost, String? authKey, required String deviceName}) async {
    starts++;
    lastAuthKey = authKey;
    return endpoint;
  }

  @override
  Future<void> stop() async {}
  @override
  Future<void> keepAlive(bool on) async {
    alive.add(on);
  }

  final alive = <bool>[];
}

MediaItem item(String id, {bool priv = false, String owner = 'u1', bool video = false}) => MediaItem(
      id: id,
      ownerId: owner,
      ownerName: 'Sam',
      filename: '$id.jpg',
      mime: video ? 'video/mp4' : 'image/jpeg',
      kind: video ? 'video' : 'photo',
      sha256: 'abc$id',
      sizeBytes: 1024,
      takenAt: DateTime.utc(2026, 5, 1, 12),
      folder: 'Camera',
      visibility: priv ? 'private' : 'shared',
    );

void main() {
  group('decideSync', () {
    const base = SyncSettings(folders: ['/a']);
    SyncDecision d(SyncSettings s, SyncRoute r,
            {NetworkKind n = NetworkKind.wifi, bool charging = true, int bytes = 0, bool manual = false}) =>
        decideSync(settings: s, route: r, network: n, charging: charging, mobileBytesToday: bytes, manual: manual);

    test('home route follows the auto switch; manual overrides it', () {
      expect(d(base, SyncRoute.lan).allowed, isTrue);
      final off = base.copyWith(autoOnHome: false);
      expect(d(off, SyncRoute.lan).allowed, isFalse);
      expect(d(off, SyncRoute.lan, manual: true).allowed, isTrue);
    });

    test('internet sync is off by default, but manual works', () {
      expect(d(base, SyncRoute.tunnel).allowed, isFalse);
      expect(d(base, SyncRoute.tunnel, manual: true).allowed, isTrue);
    });

    test('over the internet: mobile data, charging and daily cap', () {
      final on = base.copyWith(overInternet: true);
      expect(d(on, SyncRoute.tunnel).allowed, isTrue);
      expect(d(on, SyncRoute.tunnel, n: NetworkKind.mobile).allowed, isFalse);
      final mobile = on.copyWith(allowMobileData: true);
      expect(d(mobile, SyncRoute.tunnel, n: NetworkKind.mobile).allowed, isTrue);
      expect(d(mobile, SyncRoute.tunnel, n: NetworkKind.mobile, charging: false).allowed, isFalse);
      expect(d(mobile.copyWith(onlyWhileCharging: false), SyncRoute.tunnel, n: NetworkKind.mobile, bytes: 600 * 1024 * 1024).allowed, isFalse);
    });

    test('unreachable server and no folders always block', () {
      expect(d(base, SyncRoute.none, manual: true).allowed, isFalse);
      expect(d(const SyncSettings(), SyncRoute.lan).allowed, isFalse);
      expect(d(base.copyWith(disabled: {'/a'}), SyncRoute.lan).allowed, isFalse);
    });

    test('free-up is off by default and settings round-trip', () {
      expect(const SyncSettings().freeUpSpace, isFalse);
      final s = base.copyWith(overInternet: true, freeUpSpace: true, disabled: {'/b'});
      final r = SyncSettings.fromJson(jsonDecode(jsonEncode(s.toJson())));
      expect(r.overInternet, isTrue);
      expect(r.freeUpSpace, isTrue);
      expect(r.disabled, {'/b'});
    });
  });

  group('SyncEngine', () {
    late MemSource src;
    late FakeMediaApi api;
    late SyncStore store;
    setUp(() {
      src = MemSource()
        ..put('/DCIM/a.jpg', List.generate(10, (i) => i))
        ..put('/DCIM/b.jpg', List.generate(7, (i) => 100 + i));
      api = FakeMediaApi();
      store = SyncStore();
    });

    test('uploads in chunks and verifies bytes arrive intact', () async {
      final s = await SyncEngine(api, src, store).run(['/DCIM']);
      expect(s.uploaded, 2);
      expect(s.interrupted, isFalse);
      expect(api.stored, {sha256Hex(src.files['/DCIM/a.jpg']!), sha256Hex(src.files['/DCIM/b.jpg']!)});
      // Second run has nothing to do.
      expect((await SyncEngine(api, src, store).run(['/DCIM'])).uploaded, 0);
    });

    test('offline server storage stops the run without marking files as failed', () async {
      api.storageOffline = true;
      final s = await SyncEngine(api, src, store).run(['/DCIM']);
      expect(s.stopReason, 'Server storage is offline');
      expect(s.interrupted, isTrue);
      expect(s.failed, 0);
      expect(store.failures, isEmpty);
      expect(api.calls.where((c) => c.startsWith('start')), hasLength(1));
      // Nothing is lost: the next run uploads everything.
      api.storageOffline = false;
      expect((await SyncEngine(api, src, store).run(['/DCIM'])).uploaded, 2);
    });

    test('network loss stops cleanly and the next run resumes from the offset', () async {
      api.failChunkAfter = 1;
      final s1 = await SyncEngine(api, src, store).run(['/DCIM']);
      expect(s1.interrupted, isTrue);
      expect(s1.stopReason, 'Connection lost');
      final partial = api.received.values.first.length;
      expect(partial, greaterThan(0));
      api.failChunkAfter = -1;
      final s2 = await SyncEngine(api, src, store).run(['/DCIM']);
      expect(s2.interrupted, isFalse);
      expect(api.stored.length, 2);
      // Bytes were not duplicated.
      for (final f in src.files.values) {
        expect(api.stored.contains(sha256Hex(f)), isTrue);
      }
    });

    test('files already on the server are skipped, not re-sent', () async {
      api.stored.add(sha256Hex(src.files['/DCIM/a.jpg']!));
      final s = await SyncEngine(api, src, store).run(['/DCIM']);
      expect(s.skipped, 1);
      expect(s.uploaded, 1);
    });

    test('shouldContinue stops between files', () async {
      var n = 0;
      api.chunkSize = 1000;
      final s = await SyncEngine(api, src, store).run(['/DCIM'], shouldContinue: () => n++ < 1);
      expect(s.interrupted, isTrue);
      expect(s.uploaded, 1);
    });

    test('free up deletes only server-confirmed, unchanged files', () async {
      await SyncEngine(api, src, store).run(['/DCIM']);
      final engine = SyncEngine(api, src, store);
      // The server "loses" one file: it must not be reclaimable.
      api.stored.remove(sha256Hex(src.files['/DCIM/b.jpg']!));
      final items = await engine.reclaimable(['/DCIM']);
      expect(items.map((m) => m.name), ['a.jpg']);
      // The file is edited after the check: it must survive.
      src.files['/DCIM/a.jpg'] = [9, 9, 9];
      expect(await engine.freeUp(items), 0);
      expect(src.deleted, isEmpty);
    });

    test('free up removes confirmed files', () async {
      await SyncEngine(api, src, store).run(['/DCIM']);
      final engine = SyncEngine(api, src, store);
      final removed = await engine.freeUp(await engine.reclaimable(['/DCIM']));
      expect(removed, 2);
      expect(src.files, isEmpty);
    });
  });

  group('SyncController', () {
    test('auto-syncs on home route, blocks when away and internet is off', () async {
      final src = MemSource()..put('/DCIM/a.jpg', [1, 2, 3]);
      final api = FakeMediaApi();
      final c = SyncController(api: api, source: src, conditions: FakeConditions());
      await c.update(const SyncSettings(folders: ['/DCIM']));
      await c.syncNow();
      expect(api.stored, isNotEmpty);
      expect(c.route, SyncRoute.lan);

      api.reachable = false;
      await c.syncNow(manual: true);
      expect(c.phase, SyncPhase.blocked);
      expect(c.message, contains('not reachable'));
      c.dispose();
    });

    test('holds the Android keep-alive only while a sync runs', () async {
      final src = MemSource()..put('/DCIM/a.jpg', [1, 2, 3]);
      final api = FakeMediaApi();
      final bridge = FakeBridge(null);
      final c = SyncController(
        api: api,
        source: src,
        conditions: FakeConditions(),
        resolver: RouteResolver(
          api: api,
          bridge: bridge,
          deviceName: 't',
          probeClient: MockClient((req) async => http.Response('{}', 200)),
        ),
      );
      await c.update(const SyncSettings(folders: ['/DCIM']));
      await c.syncNow();
      expect(bridge.alive, [true, false]);
      c.dispose();
    });

    test('free-up after backup only runs when enabled', () async {
      final src = MemSource()..put('/DCIM/a.jpg', [1, 2, 3]);
      final api = FakeMediaApi();
      final c = SyncController(api: api, source: src, conditions: FakeConditions());
      await c.update(const SyncSettings(folders: ['/DCIM']));
      await c.syncNow();
      expect(src.deleted, isEmpty);

      final src2 = MemSource()..put('/DCIM/z.jpg', [4, 5, 6]);
      final c2 = SyncController(api: FakeMediaApi(), source: src2, conditions: FakeConditions());
      await c2.update(const SyncSettings(folders: ['/DCIM'], freeUpSpace: true));
      await c2.syncNow();
      expect(src2.deleted, ['/DCIM/z.jpg']);
      c.dispose();
      c2.dispose();
    });
  });

  group('AndroidNetBridge', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const ch = MethodChannel('app.homeops/net');
    final calls = <MethodCall>[];
    void mock(Future<Object?> Function(MethodCall) h) {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, (c) {
        calls.add(c);
        return h(c);
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(ch, null));
    }

    test('unavailable when the library is not bundled', () async {
      calls.clear();
      mock((c) async => c.method == 'available' ? false : null);
      final b = AndroidNetBridge(stateDir: '/s');
      await b.init();
      expect(b.available, isFalse);
      expect(await b.start(tailnetHost: 'h.ts.net', deviceName: 'p'), isNull);
      expect(calls.map((c) => c.method), ['available']);
    });

    test('start passes the target on :443 and parses the endpoint', () async {
      calls.clear();
      mock((c) async => switch (c.method) {
            'available' => true,
            'start' => '{"listen":"127.0.0.1:4242","token":"t0k"}',
            _ => null,
          });
      final b = AndroidNetBridge(stateDir: '/s');
      await b.init();
      final ep = await b.start(tailnetHost: 'h.ts.net', authKey: 'k', deviceName: 'pixel');
      expect(ep!.baseUrl, 'http://127.0.0.1:4242');
      expect(ep.headers['x-homeops-net-token'], 't0k');
      final args = calls.last.arguments as Map;
      expect(args['target'], 'h.ts.net:443');
      expect(args['authKey'], 'k');
      await b.keepAlive(true);
      expect(calls.last.method, 'keepAlive');
    });

    test('a failing foreground service never breaks a backup', () async {
      mock((c) async {
        if (c.method == 'available') return true;
        throw PlatformException(code: 'x');
      });
      final b = AndroidNetBridge(stateDir: '/s');
      await b.init();
      await b.keepAlive(true); // must not throw
    });
  });

  group('pairing and routing', () {
    String payload(Map<String, Object?> m) => base64Url.encode(utf8.encode(jsonEncode(m)));

    test('parses the QR payload and rejects junk', () {
      final p = PairingInfo.parse(payload({
        'v': 1,
        'server_name': 'Home',
        'lan_url': 'http://192.168.1.5:8080',
        'tailnet_host': 'homeops.tail1234.ts.net',
        'preauth_key': 'tskey-xyz',
        'pairing_code': 'ABC123',
      }))!;
      expect(p.code, 'ABC123');
      expect(p.preauthKey, 'tskey-xyz');
      expect(p.toStored().containsKey('preauth_key'), isFalse); // one-time key is not persisted
      expect(PairingInfo.parse('not base64 !!'), isNull);
      expect(PairingInfo.parse(payload({'v': 2, 'pairing_code': 'x'})), isNull);
    });

    ApiClient api0() => ApiClient(baseUrl: 'http://home', tokenStore: MemoryTokenStore());

    test('uses the home address when it answers', () async {
      final api = api0();
      final r = RouteResolver(
        api: api,
        bridge: FakeBridge(null),
        deviceName: 't',
        probeClient: MockClient((req) async => http.Response('{}', 200)),
      )..pairing = const PairingInfo(code: '', lanUrl: '', tailnetHost: 'h.ts.net');
      expect(await r.resolve(), SyncRoute.lan);
      expect(api.routeUrl, isNull);
    });

    test('falls back to the tunnel, passes the one-time key once, and never changes the cache identity', () async {
      final api = api0();
      final bridge = FakeBridge(const NetEndpoint('http://127.0.0.1:9999', {'x-homeops-net-token': 'tok'}));
      final r = RouteResolver(
        api: api,
        bridge: bridge,
        deviceName: 't',
        probeClient: MockClient((req) async {
          if (req.url.host == '127.0.0.1') {
            expect(req.headers['x-homeops-net-token'], 'tok');
            return http.Response('{}', 200);
          }
          throw const SocketException('no route');
        }),
      );
      r.adoptPairing(const PairingInfo(code: 'c', lanUrl: '', tailnetHost: 'h.ts.net', preauthKey: 'tskey-1'));
      expect(await r.resolve(), SyncRoute.tunnel);
      expect(bridge.lastAuthKey, 'tskey-1');
      expect(api.routeUrl, 'http://127.0.0.1:9999');
      expect(api.extraHeaders['x-homeops-net-token'], 'tok');
      expect(api.baseUrl, 'http://home');
      await r.resolve();
      expect(bridge.lastAuthKey, isNull); // key spent
    });

    test('away with the Tailscale app on: reaches the tailnet name directly, no embedded node', () async {
      final api = api0();
      final bridge = FakeBridge(const NetEndpoint('http://127.0.0.1:9', {'x-homeops-net-token': 't'}));
      final seen = <String>[];
      final r = RouteResolver(
        api: api,
        bridge: bridge,
        deviceName: 't',
        probeClient: MockClient((req) async {
          seen.add(req.url.host);
          if (req.url.host == 'h.ts.net') return http.Response('{}', 200);
          throw const SocketException('unreachable');
        }),
      )..pairing = const PairingInfo(code: '', lanUrl: '', tailnetHost: 'h.ts.net');
      expect(await r.resolve(), SyncRoute.tunnel);
      expect(api.routeUrl, 'https://h.ts.net');
      expect(bridge.starts, 0);
      expect(seen.first, 'home'); // home is always tried first
    });

    test('a typed away address wins over the server-advertised one', () async {
      final api = api0();
      final r = RouteResolver(
        api: api,
        bridge: const UnavailableNetBridge(),
        deviceName: 't',
        probeClient: MockClient((req) async {
          if (req.url.host == 'mine.example') return http.Response('{}', 200);
          throw const SocketException('x');
        }),
      )
        ..pairing = const PairingInfo(code: '', lanUrl: '', tailnetHost: 'h.ts.net')
        ..awayOverride = 'https://mine.example/';
      expect(await r.resolve(), SyncRoute.tunnel);
      expect(api.routeUrl, 'https://mine.example');
    });

    test('the saved home address is tried before the advertised one', () async {
      final api = api0();
      final seen = <String>[];
      final r = RouteResolver(
        api: api,
        bridge: const UnavailableNetBridge(),
        deviceName: 't',
        probeClient: MockClient((req) async {
          seen.add(req.url.host);
          return http.Response('{}', 200);
        }),
      )..pairing = const PairingInfo(code: '', lanUrl: 'http://homelab.local:8080', tailnetHost: '');
      expect(await r.resolve(), SyncRoute.lan);
      expect(seen, ['home']);
      expect(api.routeUrl, isNull);
    });

    test('a failed request finds the way and is retried once', () async {
      var awayUp = false;
      final hosts = <String>[];
      final api = ApiClient(
        baseUrl: 'http://home',
        tokenStore: MemoryTokenStore()..access = 'a',
        httpClient: MockClient((req) async {
          hosts.add(req.url.host);
          if (req.url.host == 'home') throw const SocketException('not at home');
          return http.Response(jsonEncode({'count': 3, 'size_bytes': 0, 'folders': []}), 200);
        }),
      );
      final r = RouteResolver(
        api: api,
        bridge: const UnavailableNetBridge(),
        deviceName: 't',
        probeClient: MockClient((req) async {
          if (req.url.host == 'h.ts.net') {
            awayUp = true;
            return http.Response('{}', 200);
          }
          throw const SocketException('x');
        }),
      )..pairing = const PairingInfo(code: '', lanUrl: '', tailnetHost: 'h.ts.net');
      api.onUnreachable = r.recover;
      final sum = await api.getMediaSummary();
      expect(sum.count, 3);
      expect(awayUp, isTrue);
      expect(hosts, ['home', 'h.ts.net']);
    });

    test('recovery is rate-limited and reports false when nothing changed', () async {
      final api = api0();
      var probes = 0;
      final r = RouteResolver(
        api: api,
        bridge: const UnavailableNetBridge(),
        deviceName: 't',
        probeClient: MockClient((req) async {
          probes++;
          throw const SocketException('x');
        }),
      );
      expect(await r.recover(), isFalse);
      final after = probes;
      expect(await r.recover(), isFalse); // within the cool-down: no new probes
      expect(probes, after);
    });

    test('reports none when neither route answers', () async {
      final api = api0();
      final r = RouteResolver(
        api: api,
        bridge: const UnavailableNetBridge(),
        deviceName: 't',
        probeClient: MockClient((req) async => throw const SocketException('x')),
      )..pairing = const PairingInfo(code: '', lanUrl: '', tailnetHost: 'h.ts.net');
      expect(await r.resolve(), SyncRoute.none);
    });
  });

  group('ApiClient media, usage and devices', () {
    test('requests go to the tunnel URL when a route is set', () async {
      final seen = <Uri>[];
      final api = ApiClient(
        baseUrl: 'http://home',
        tokenStore: MemoryTokenStore()..access = 'a',
        httpClient: MockClient((req) async {
          seen.add(req.url);
          return http.Response(jsonEncode({'count': 0, 'size_bytes': 0, 'folders': []}), 200);
        }),
      );
      api.routeUrl = 'http://127.0.0.1:7777';
      await api.getMediaSummary();
      expect(seen.single.host, '127.0.0.1');
      expect(seen.single.port, 7777);
    });

    test('appendChunk returns the server offset on 409 so the caller continues', () async {
      final api = ApiClient(
        baseUrl: 'http://home',
        tokenStore: MemoryTokenStore()..access = 'a',
        httpClient: MockClient((req) async {
          if (req.method == 'PATCH') return http.Response(jsonEncode({'code': 'conflict', 'message': 'offset'}), 409);
          return http.Response(jsonEncode({'offset': 8}), 200);
        }),
      );
      expect(await api.appendChunk('u', 0, [1, 2]), 8);
    });

    test('pairDevice stores the session without a login', () async {
      final tokens = MemoryTokenStore();
      final api = ApiClient(
        baseUrl: 'http://home',
        tokenStore: tokens,
        httpClient: MockClient((req) async {
          expect(req.url.path, '/devices/pair');
          expect(req.headers.containsKey('authorization'), isFalse);
          return http.Response(
            jsonEncode({
              'access_token': 'A',
              'refresh_token': 'R',
              'memberships': [
                {'id': 'hh', 'role': 'member'}
              ],
              'user': {'id': 'u9', 'email': 'a@b.c', 'display_name': 'A'},
            }),
            200,
          );
        }),
      );
      await api.pairDevice(code: 'ABC', deviceName: 'phone', platform: 'android');
      expect(tokens.access, 'A');
      expect(api.userId, 'u9');
    });
  });

  group('screens', () {
    Future<void> pump(WidgetTester t, Widget w) async {
      t.view.physicalSize = const Size(900, 1400);
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(home: Scaffold(body: w)));
      await t.pumpAndSettle();
    }

    testWidgets('More lists the moved features and navigates', (t) async {
      AppScreen? went;
      await pump(t, MoreScreen(onGo: (s) => went = s, reminderBadge: 2));
      for (final label in ['Grocery', 'Shopping', 'Reminders', 'Notes', 'Sync', 'Settings']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.text('2 due'), findsOneWidget);
      await t.tap(find.text('Shopping'));
      expect(went, AppScreen.shopping);
    });

    testWidgets('Gallery shows a lock on private items and can flip visibility', (t) async {
      final api = FakeMediaApi()..library = [item('a', priv: true), item('b')];
      final ctl = SyncController(api: api, source: MemSource(), conditions: FakeConditions());
      await pump(t, GalleryScreen(api: api, sync: ctl, onOpenSync: () {}));
      expect(find.byIcon(Icons.lock), findsOneWidget);
      expect(find.text('2 items · 4.0 KB on your home server'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('media-a')));
      await t.pumpAndSettle();
      expect(find.text('Make shared'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('toggle-private')));
      await t.pumpAndSettle();
      expect(api.calls, contains('visibility a shared'));
      expect(find.byIcon(Icons.lock), findsNothing);
    });

    testWidgets('Gallery empty state points to Sync', (t) async {
      final api = FakeMediaApi();
      final ctl = SyncController(api: api, source: MemSource(), conditions: FakeConditions());
      var opened = false;
      await pump(t, GalleryScreen(api: api, sync: ctl, onOpenSync: () => opened = true));
      await t.tap(find.text('Open Sync'));
      expect(opened, isTrue);
    });

    testWidgets('Sync: free-up is off by default, folder can be added and toggled', (t) async {
      final api = FakeMediaApi();
      final ctl = SyncController(api: api, source: MemSource(), conditions: FakeConditions());
      await pump(t, SyncScreen(api: api, sync: ctl, pickFolder: () async => '/storage/DCIM/Camera'));
      expect(t.widget<SwitchListTile>(find.byKey(const ValueKey('free-up'))).value, isFalse);
      expect(t.widget<SwitchListTile>(find.byKey(const ValueKey('over-internet'))).value, isFalse);
      expect(find.text('Clear backed-up media'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('add-folder')));
      await t.pumpAndSettle();
      expect(ctl.settings.folders, ['/storage/DCIM/Camera']);
      await t.tap(find.byKey(const ValueKey('folder-/storage/DCIM/Camera')));
      await t.pumpAndSettle();
      expect(ctl.settings.activeFolders, isEmpty);
      await t.tap(find.byKey(const ValueKey('free-up')));
      await t.pumpAndSettle();
      expect(ctl.settings.freeUpSpace, isTrue);
    });

    testWidgets('Sync: clear backed-up media needs confirmation and respects the server check', (t) async {
      final src = MemSource()..put('/DCIM/a.jpg', [1, 2, 3]);
      final api = FakeMediaApi();
      final ctl = SyncController(api: api, source: src, conditions: FakeConditions());
      await ctl.update(const SyncSettings(folders: ['/DCIM']));
      await ctl.syncNow();
      await pump(t, SyncScreen(api: api, sync: ctl, pickFolder: () async => null));
      await t.tap(find.byKey(const ValueKey('clear-backed-up')));
      await t.pumpAndSettle();
      expect(find.textContaining('Clear 1 backed-up files?'), findsOneWidget);
      expect(src.deleted, isEmpty);
      await t.tap(find.widgetWithText(FilledButton, 'Clear from this device'));
      await t.pumpAndSettle();
      expect(src.deleted, ['/DCIM/a.jpg']);
    });

    testWidgets('Usage chart, custom metric and projection render', (t) async {
      final api = _UsageApi();
      await pump(t, UsageView(api: api));
      expect(find.text('Electricity'), findsOneWidget);
      expect(find.text('Water'), findsOneWidget);
      expect(find.byKey(const ValueKey('usage-chart')), findsOneWidget);
      expect(find.text('Smart plug · real kWh'), findsOneWidget);
      expect(find.textContaining('Projected'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('metric-water')));
      await t.pumpAndSettle();
      expect(find.text('Manual readings'), findsOneWidget);
      expect(find.byKey(const ValueKey('add-reading')), findsOneWidget);
    });

    testWidgets('Health shows live numbers and battery health', (t) async {
      await pump(t, HealthView(api: _UsageApi()));
      expect(find.text('42%'), findsOneWidget);
      expect(find.text('55°C'), findsOneWidget);
      expect(find.text('Health 81%'), findsOneWidget);
    });

    testWidgets('Devices: add device shows a QR and the pairing text', (t) async {
      await pump(t, DevicesSection(api: _UsageApi()));
      expect(find.text('Pixel 8'), findsOneWidget);
      await t.tap(find.byKey(const ValueKey('add-device')));
      await t.pumpAndSettle();
      expect(find.byKey(const ValueKey('pairing-qr')), findsOneWidget);
      expect(find.text('PAYLOAD'), findsOneWidget);
    });
  });
}

class _UsageApi extends ApiClient {
  _UsageApi() : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore()) {
    userRole = 'admin';
  }

  static const _cur = UsageCurrent(120, 310, 280, 10, 250, false);

  UsageMetric _m(String key, String name, String unit, String source) => UsageMetric(
        id: key,
        key: key,
        name: name,
        unit: unit,
        source: source,
        cycleDay: 1,
        historyMonths: 6,
        isDefault: key == 'electricity',
        current: _cur,
      );

  @override
  Future<List<UsageMetric>> getUsageMetrics() async =>
      [_m('electricity', 'Electricity', 'kWh', 'plug'), _m('water', 'Water', 'm³', 'manual')];

  @override
  Future<UsageSeries> getUsageSeries(String id, {int? months}) async => UsageSeries(
        (await getUsageMetrics()).firstWhere((m) => m.id == id),
        [for (var i = 0; i < 6; i++) UsagePeriod(DateTime(2026, 1 + i), 200.0 + i * 10, i == 5, false)],
        _cur,
      );

  @override
  Future<HostHealth> getHostHealth() async => HostHealth(
        'laptop',
        HealthSample(
          ts: DateTime.now(),
          stale: false,
          cpuPct: 20,
          memPct: 42,
          memUsedBytes: 4 << 30,
          memTotalBytes: 8 << 30,
          load1: 0.5,
          tempC: 55,
          battery: const BatteryInfo(capacityPct: 90, status: 'Full', healthPct: 81, cycles: 210),
          disks: const [DiskInfo('/', 100, 1000)],
        ),
        const [10, 20, 30],
        const [0.1, 0.2],
      );

  @override
  Future<List<DeviceInfo>> getDevices({bool all = false}) async =>
      [DeviceInfo('d1', 'Pixel 8', 'android', 'Sam', DateTime.utc(2026, 5, 1))];

  @override
  Future<PairingOffer> createPairing() async =>
      PairingOffer('C', DateTime.now().add(const Duration(minutes: 10)), true, 'PAYLOAD');
}
