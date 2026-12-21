import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'security.dart';

/// A single-use pre-authorized key that lets one new device join the tailnet.
class TailnetKey {
  final String id;
  final String key;
  const TailnetKey(this.id, this.key);
}

/// The slice of the Tailscale control-plane API HomeOps needs (plan §4).
/// Tests use a fake; production uses [HttpTailscaleClient].
abstract class TailscaleClient {
  Future<TailnetKey> createPairingKey(Duration ttl);
  Future<void> deleteDevice(String nodeId);
}

/// Tailscale API client authenticated with an OAuth client (scopes: auth keys
/// + devices). The secret lives only in the server environment.
class HttpTailscaleClient implements TailscaleClient {
  final String clientId;
  final String clientSecret;
  final String tailnet;
  final Uri apiBase;
  final http.Client _http;

  HttpTailscaleClient(this.clientId, this.clientSecret,
      {this.tailnet = '-', Uri? apiBase, http.Client? client})
      : apiBase = apiBase ?? Uri.parse('https://api.tailscale.com'),
        _http = client ?? http.Client();

  Future<String> _token() async {
    final res = await _http.post(apiBase.resolve('/api/v2/oauth/token'), body: {
      'client_id': clientId,
      'client_secret': clientSecret,
      'grant_type': 'client_credentials',
    });
    if (res.statusCode != 200) {
      throw ApiException.internal('tailscale authentication failed');
    }
    return (jsonDecode(res.body) as Map)['access_token'] as String;
  }

  @override
  Future<TailnetKey> createPairingKey(Duration ttl) async {
    final token = await _token();
    final res = await _http.post(
      apiBase.resolve('/api/v2/tailnet/$tailnet/keys'),
      headers: {
        'authorization': 'Bearer $token',
        'content-type': 'application/json',
      },
      body: jsonEncode({
        'capabilities': {
          'devices': {
            'create': {
              'reusable': false,
              'ephemeral': false,
              'preauthorized': true,
              'tags': ['tag:homeops-client'],
            }
          }
        },
        'expirySeconds': ttl.inSeconds,
        'description': 'homeops pairing',
      }),
    );
    if (res.statusCode != 200) {
      throw ApiException.internal('could not create a tailnet pairing key');
    }
    final j = jsonDecode(res.body) as Map;
    return TailnetKey(j['id'].toString(), j['key'].toString());
  }

  @override
  Future<void> deleteDevice(String nodeId) async {
    final token = await _token();
    final res = await _http.delete(apiBase.resolve('/api/v2/device/$nodeId'),
        headers: {'authorization': 'Bearer $token'});
    if (res.statusCode != 200 && res.statusCode != 404) {
      throw ApiException.internal('could not remove the tailnet device');
    }
  }
}

const _platforms = {'android', 'ios', 'windows', 'linux', 'macos', 'web'};
const pairingTtl = Duration(minutes: 10);

class DevicesHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final TailscaleClient? tailscale;
  final RateLimiter pairLimiter = RateLimiter(maxAttempts: 10);

  DevicesHandler(this.db, this.config, this.auth, this.tailscale);

  DateTime _now() => DateTime.now().toUtc();

  Map<String, Object?> _json(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'user_id': r['user_id'].toString(),
        if (r['user_name'] != null) 'user_name': r['user_name'],
        'name': r['name'],
        'platform': r['platform'],
        'last_seen_at': asDateTime(r['last_seen_at'])?.toIso8601String(),
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
      };

  /// POST /devices/pairing — pairs one of your own devices. A code signs its
  /// bearer in as the account it was made for, so nobody, admin included, may
  /// make one for another person: that would expose their private photos.
  Future<Response> createPairing(Request req, AuthUser user) async {
    final body = await readJsonBody(req);
    final hid = await resolveHousehold(auth, user, null);
    final requested = optString(body, 'user_id');
    if (requested != null && requested != user.id) {
      throw ApiException.forbidden('you can only pair your own devices');
    }
    final target = user.id;

    TailnetKey? key;
    final ts = tailscale;
    if (ts != null) key = await ts.createPairingKey(pairingTtl);

    final code = randomToken(24);
    final expires = _now().add(pairingTtl);
    await db.query('''
      INSERT INTO pairing_codes(code_hash, user_id, household_id, created_by, tailnet_key_id, expires_at)
      VALUES (@h, @u, @hh, @by, @k, @exp)
    ''', {
      'h': sha256Hex(code),
      'u': target,
      'hh': hid,
      'by': user.id,
      'k': key?.id,
      'exp': expires,
    });
    final payload = {
      'v': 1,
      'server_name': config.dockerHostName,
      'lan_url': config.serverLanUrl,
      'tailnet_host': config.serverTailnetHost,
      'preauth_key': key?.key,
      'cert_fingerprint': config.serverCertFingerprint,
      'pairing_code': code,
    };
    return jsonOk({
      'pairing_code': code,
      'expires_at': expires.toIso8601String(),
      'tailnet_enabled': key != null,
      'qr_payload': base64Url.encode(utf8.encode(jsonEncode(payload))),
    }, status: 201);
  }

  /// POST /devices/pair (public) — exchanges a single-use code for a device
  /// session. The code is claimed atomically so it can never be used twice.
  Future<Response> pair(Request req) async {
    final ip = clientIp(req);
    if (!pairLimiter.allow('pair|$ip', _now())) {
      throw ApiException.tooManyRequests();
    }
    final b = await readJsonBody(req);
    final code = reqString(b, 'pairing_code');
    final name = reqString(b, 'device_name');
    final platform = reqString(b, 'platform');
    if (name.length > 80) {
      throw ApiException.unprocessable('device_name is too long', {'device_name': 'too_long'});
    }
    if (!_platforms.contains(platform)) {
      throw ApiException.unprocessable('unknown platform', {'platform': 'invalid'});
    }
    final claimed = await db.queryOne('''
      UPDATE pairing_codes SET used_at = now()
      WHERE code_hash = @h AND used_at IS NULL AND expires_at > now()
      RETURNING user_id, household_id
    ''', {'h': sha256Hex(code)});
    if (claimed == null) {
      throw ApiException.unauthorized('invalid or expired pairing code');
    }
    final userId = claimed['user_id'].toString();
    final (session, family) = await auth.issueDeviceSession(userId, name);
    final dev = await db.queryOne('''
      INSERT INTO devices(user_id, household_id, name, platform, tailnet_node_id, session_family)
      VALUES (@u, @h, @n, @p, @node, @fam::uuid)
      RETURNING *
    ''', {
      'u': userId,
      'h': claimed['household_id'].toString(),
      'n': name,
      'p': platform,
      'node': optString(b, 'node_id'),
      'fam': family,
    });
    return jsonOk({...session.toJson(), 'device': _json(dev!)}, status: 201);
  }

  /// GET /devices/connection — how to reach this server: the home address and
  /// the private-network name. Lets an already-signed-in app learn where to go
  /// when it is away from home. Contains no secrets.
  Future<Response> connection(Request req, AuthUser user) async =>
      jsonOk({
        'lan_url': config.serverLanUrl,
        'tailnet_host': config.serverTailnetHost,
      });

  /// GET /devices — your devices; admins can pass `all=1` for the household.
  Future<Response> list(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final all = req.url.queryParameters['all'] == '1';
    if (all) await resolveHousehold(auth, user, hid, adminOnly: true);
    final rows = await db.query('''
      SELECT d.*, u.display_name AS user_name FROM devices d
      JOIN users u ON u.id = d.user_id
      WHERE d.household_id = @h AND d.revoked_at IS NULL
        ${all ? '' : 'AND d.user_id = @u'}
      ORDER BY d.created_at DESC
    ''', {'h': hid, if (!all) 'u': user.id});
    return jsonOk({'items': rows.map(_json).toList()});
  }

  /// DELETE /devices/{id} — owner or admin. Revokes the device's sessions and
  /// removes its tailnet node (best effort: a Tailscale outage must not keep
  /// a revoked device logged in).
  Future<Response> revoke(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null);
    final row = await db.queryOne(
        'SELECT * FROM devices WHERE id = @id::uuid AND household_id = @h AND revoked_at IS NULL',
        {'id': id, 'h': hid});
    if (row == null) throw ApiException.notFound('device not found');
    if (row['user_id'].toString() != user.id) {
      await resolveHousehold(auth, user, hid, adminOnly: true);
    }
    await db.query('UPDATE devices SET revoked_at = now() WHERE id = @id::uuid', {'id': id});
    final family = row['session_family'];
    if (family != null) {
      await db.query(
          'UPDATE sessions SET revoked_at = now() WHERE family_id = @f::uuid AND revoked_at IS NULL',
          {'f': family.toString()});
    }
    var tailnetRemoved = false;
    final node = row['tailnet_node_id'];
    if (node != null && tailscale != null) {
      try {
        await tailscale!.deleteDevice(node.toString());
        tailnetRemoved = true;
      } catch (e) {
        stderr.writeln('tailnet device removal failed: $e');
      }
    }
    await audit(db, hid, user.id, 'device', id, 'revoke');
    return jsonOk({'ok': true, 'tailnet_removed': tailnetRemoved});
  }
}
