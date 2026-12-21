import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../api_client.dart';
import 'sync_models.dart';

/// What a pairing QR code carries (see POST /devices/pairing).
class PairingInfo {
  final String code;
  final String lanUrl;
  final String tailnetHost;
  final String? preauthKey;
  final String serverName;
  const PairingInfo({
    required this.code,
    required this.lanUrl,
    required this.tailnetHost,
    this.preauthKey,
    this.serverName = '',
  });

  /// Parses the base64url JSON payload shown as a QR code (or pasted).
  /// Returns null when it is not a HomeOps pairing payload.
  static PairingInfo? parse(String payload) {
    try {
      final text = utf8.decode(base64Url.decode(base64Url.normalize(payload.trim())));
      final j = jsonDecode(text);
      if (j is! Map || j['v'] != 1 || j['pairing_code'] is! String) return null;
      String s(String k) => (j[k] ?? '').toString();
      return PairingInfo(
        code: s('pairing_code'),
        lanUrl: s('lan_url'),
        tailnetHost: s('tailnet_host'),
        preauthKey: (j['preauth_key'] as String?)?.isEmpty ?? true ? null : j['preauth_key'] as String,
        serverName: s('server_name'),
      );
    } catch (_) {
      return null;
    }
  }

  /// What is kept after pairing (the one-time key and code are NOT stored).
  Map<String, Object?> toStored() => {
        'lan_url': lanUrl,
        'tailnet_host': tailnetHost,
        'server_name': serverName,
      };

  static PairingInfo? fromStored(Object? j) {
    if (j is! Map) return null;
    return PairingInfo(
      code: '',
      lanUrl: (j['lan_url'] ?? '').toString(),
      tailnetHost: (j['tailnet_host'] ?? '').toString(),
      serverName: (j['server_name'] ?? '').toString(),
    );
  }
}

/// A local HTTP endpoint that forwards into the private tunnel.
class NetEndpoint {
  final String baseUrl; // http://127.0.0.1:PORT
  final Map<String, String> headers; // proxy token
  const NetEndpoint(this.baseUrl, this.headers);
}

/// The embedded Tailscale node. The app talks to it over loopback only; it
/// joins the tailnet by itself, so no VPN app or system VPN is involved.
abstract class NetBridge {
  /// False when this platform has no embedded tunnel (yet).
  bool get available;

  /// Starts the node (idempotent) and returns the local endpoint that reaches
  /// `<tailnetHost>:443`. [authKey] is only needed the first time.
  Future<NetEndpoint?> start({required String tailnetHost, String? authKey, required String deviceName});

  Future<void> stop();

  /// Android: hold a foreground service while a backup runs. No-op elsewhere.
  Future<void> keepAlive(bool on);
}

class UnavailableNetBridge implements NetBridge {
  const UnavailableNetBridge();
  @override
  bool get available => false;
  @override
  Future<NetEndpoint?> start({required String tailnetHost, String? authKey, required String deviceName}) async => null;
  @override
  Future<void> stop() async {}
  @override
  Future<void> keepAlive(bool on) async {}
}

/// Runs the bundled `homeops-net` helper (Go, tsnet) next to the app. Used on
/// Windows, Linux and macOS. The helper prints one JSON line with its local
/// address and token, then serves until killed.
class ProcessNetBridge implements NetBridge {
  final String executable;
  final String stateDir;
  Process? _proc;
  NetEndpoint? _endpoint;

  ProcessNetBridge({required this.executable, required this.stateDir});

  /// The helper shipped beside the app executable, or null if absent.
  static ProcessNetBridge? bundled(String stateDir) {
    final exe = Platform.resolvedExecutable;
    final dir = File(exe).parent.path;
    final name = Platform.isWindows ? 'homeops-net.exe' : 'homeops-net';
    final f = File('$dir${Platform.pathSeparator}$name');
    return f.existsSync() ? ProcessNetBridge(executable: f.path, stateDir: stateDir) : null;
  }

  @override
  bool get available => true;

  @override
  Future<NetEndpoint?> start({required String tailnetHost, String? authKey, required String deviceName}) async {
    if (_endpoint != null && _proc != null) return _endpoint;
    final args = [
      '--state-dir', stateDir,
      '--hostname', deviceName,
      '--target', '$tailnetHost:443',
      if (authKey != null && authKey.isNotEmpty) ...['--authkey', authKey],
    ];
    final p = await Process.start(executable, args);
    _proc = p;
    final line = await p.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 60));
    final j = jsonDecode(line) as Map;
    // Keep draining output so the helper never blocks on a full pipe.
    unawaited(p.stdout.drain<void>());
    unawaited(p.stderr.drain<void>());
    unawaited(p.exitCode.then((_) {
      _proc = null;
      _endpoint = null;
    }));
    return _endpoint = NetEndpoint('http://${j['listen']}', {'x-homeops-net-token': j['token'].toString()});
  }

  @override
  Future<void> stop() async {
    _proc?.kill();
    _proc = null;
    _endpoint = null;
  }

  @override
  Future<void> keepAlive(bool on) async {}
}

/// Android: the tsnet library (homeopsnet.aar) lives in the app process and is
/// reached over a platform channel. Reports unavailable when the library was not
/// bundled (e.g. a build without the gomobile step, or a non-arm64 device).
class AndroidNetBridge implements NetBridge {
  final String stateDir;
  final MethodChannel _ch;
  bool _available = false;

  AndroidNetBridge({required this.stateDir, MethodChannel? channel})
      : _ch = channel ?? const MethodChannel('app.homeops/net');

  /// Call once before use; fills [available].
  Future<void> init() async {
    try {
      _available = await _ch.invokeMethod<bool>('available') ?? false;
    } on PlatformException {
      _available = false;
    } on MissingPluginException {
      _available = false;
    }
  }

  @override
  bool get available => _available;

  @override
  Future<NetEndpoint?> start({required String tailnetHost, String? authKey, required String deviceName}) async {
    if (!_available) return null;
    final json = await _ch.invokeMethod<String>('start', {
      'stateDir': stateDir,
      'hostname': deviceName,
      'authKey': authKey ?? '',
      'target': '$tailnetHost:443',
    });
    if (json == null) return null;
    final j = jsonDecode(json) as Map;
    return NetEndpoint('http://${j['listen']}', {'x-homeops-net-token': j['token'].toString()});
  }

  @override
  Future<void> stop() async {
    if (_available) await _ch.invokeMethod<void>('stop');
  }

  @override
  Future<void> keepAlive(bool on) async {
    if (!_available) return;
    try {
      await _ch.invokeMethod<void>('keepAlive', {'on': on});
    } on PlatformException {
      // A missing notification permission must never break a backup.
    }
  }
}

/// Chooses how to reach the server: directly when it answers (home), else
/// through the private tunnel (away). The app never asks the user.
class RouteResolver {
  final ApiClient api;
  final NetBridge bridge;
  final String deviceName;
  final http.Client _probeClient;
  final Duration probeTimeout;

  /// The URL the user configured (the home address).
  final String homeUrl;
  PairingInfo? pairing;
  String? _pendingAuthKey;

  final ValueNotifier<SyncRoute> route = ValueNotifier(SyncRoute.none);

  RouteResolver({
    required this.api,
    required this.bridge,
    required this.deviceName,
    http.Client? probeClient,
    this.probeTimeout = const Duration(milliseconds: 900),
  })  : homeUrl = api.baseUrl,
        _probeClient = probeClient ?? http.Client();

  /// Remember the one-time key from a fresh pairing so the tunnel can join.
  void adoptPairing(PairingInfo info) {
    pairing = info;
    _pendingAuthKey = info.preauthKey;
  }

  Future<bool> _probe(String base, Map<String, String> headers, Duration timeout) async {
    try {
      final r = await _probeClient.get(Uri.parse('$base/health'), headers: headers).timeout(timeout);
      return r.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  /// A fixed away-from-home address the user typed in Settings (optional).
  String? awayOverride;

  DateTime? _lastRecover;
  Future<bool>? _recovering;

  void _use(String? url, Map<String, String> headers, SyncRoute r) {
    api.routeUrl = url;
    api.extraHeaders.remove('x-homeops-net-token');
    api.extraHeaders.addAll(headers);
    route.value = r;
  }

  /// The addresses worth trying when the home address does not answer, in
  /// order: a typed override, then the server's private-network name over
  /// HTTPS. Reaching these directly works whenever the device is already on
  /// the tailnet (the Tailscale app, or any VPN) — no embedded node needed.
  List<String> get _awayCandidates {
    final host = pairing?.tailnetHost ?? '';
    final o = awayOverride?.trim() ?? '';
    return [
      if (o.isNotEmpty) o.replaceAll(RegExp(r'/+$'), ''),
      if (host.isNotEmpty) 'https://$host',
    ];
  }

  /// Re-evaluates the route. Call on start, on network changes and before a sync.
  Future<SyncRoute> resolve() async {
    // 1. Home: the saved address, then the server's advertised home address.
    final homes = <String>{homeUrl, if (pairing?.lanUrl.isNotEmpty ?? false) pairing!.lanUrl};
    for (final h in homes) {
      if (await _probe(h, const {}, probeTimeout)) {
        _use(h == api.baseUrl ? null : h, const {}, SyncRoute.lan);
        return SyncRoute.lan;
      }
    }
    // 2. Away, device already on the tailnet.
    for (final u in _awayCandidates) {
      if (await _probe(u, const {}, const Duration(seconds: 5))) {
        _use(u, const {}, SyncRoute.tunnel);
        return SyncRoute.tunnel;
      }
    }
    // 3. Away, through the embedded node (paired devices).
    final host = pairing?.tailnetHost ?? '';
    if (bridge.available && host.isNotEmpty) {
      try {
        final ep = await bridge.start(tailnetHost: host, authKey: _pendingAuthKey, deviceName: deviceName);
        if (ep != null && await _probe(ep.baseUrl, ep.headers, const Duration(seconds: 8))) {
          _pendingAuthKey = null; // single-use key is spent once the node is up
          _use(ep.baseUrl, ep.headers, SyncRoute.tunnel);
          return SyncRoute.tunnel;
        }
      } catch (_) {
        // fall through to "not reachable"
      }
    }
    _use(null, const {}, SyncRoute.none);
    return SyncRoute.none;
  }

  /// For a failed request: look for another way to the server. True when a
  /// working route was found that differs from the one that just failed.
  /// Rate-limited, and concurrent callers share one attempt.
  Future<bool> recover() {
    final running = _recovering;
    if (running != null) return running;
    final last = _lastRecover;
    if (last != null && DateTime.now().difference(last) < const Duration(seconds: 8)) {
      return Future.value(false);
    }
    final before = api.routeUrl;
    return _recovering = () async {
      try {
        final r = await resolve();
        return r != SyncRoute.none && api.routeUrl != before;
      } finally {
        _lastRecover = DateTime.now();
        _recovering = null;
      }
    }();
  }
}
