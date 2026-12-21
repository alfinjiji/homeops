import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Password hashing: PBKDF2-HMAC-SHA256 (OWASP-recommended iteration count,
/// per-password random salt). Stored as
/// `pbkdf2-sha256$<iterations>$<salt b64>$<hash b64>`.
/// (The plan named Argon2id; there is no maintained pure-Dart Argon2, and
/// PBKDF2 at 210k+ iterations is an accepted alternative — recorded in PR.)
const int kPbkdf2Iterations = 210000;

Uint8List _hmacSha256(Uint8List key, Uint8List data) {
  final h = Hmac(sha256, key);
  return Uint8List.fromList(h.convert(data).bytes);
}

Uint8List pbkdf2Sha256(String password, Uint8List salt, int iterations, int dkLen) {
  final out = BytesBuilder();
  final pwd = Uint8List.fromList(utf8.encode(password));
  var block = 1;
  while (out.length < dkLen) {
    final msg = BytesBuilder()
      ..add(salt)
      ..add([(block >> 24) & 0xff, (block >> 16) & 0xff, (block >> 8) & 0xff, block & 0xff]);
    var u = _hmacSha256(pwd, msg.takeBytes());
    final t = Uint8List.fromList(u);
    for (var i = 1; i < iterations; i++) {
      u = _hmacSha256(pwd, u);
      for (var j = 0; j < t.length; j++) {
        t[j] ^= u[j];
      }
    }
    out.add(t);
    block++;
  }
  return Uint8List.fromList(out.takeBytes().sublist(0, dkLen));
}

String hashPassword(String password, {Random? rng}) {
  final r = rng ?? Random.secure();
  final salt = Uint8List.fromList(List<int>.generate(16, (_) => r.nextInt(256)));
  final hash = pbkdf2Sha256(password, salt, kPbkdf2Iterations, 32);
  return 'pbkdf2-sha256\$$kPbkdf2Iterations\$${base64.encode(salt)}\$${base64.encode(hash)}';
}

bool verifyPassword(String password, String stored) {
  try {
    final p = stored.split('\$');
    if (p.length != 4 || p[0] != 'pbkdf2-sha256') return false;
    final iterations = int.parse(p[1]);
    final salt = Uint8List.fromList(base64.decode(p[2]));
    final expected = base64.decode(p[3]);
    final actual = pbkdf2Sha256(password, salt, iterations, expected.length);
    return _constantTimeEquals(actual, expected);
  } catch (_) {
    return false;
  }
}

/// Timing-safe comparison of two strings (agent token checks).
bool constantTimeEquals(String a, String b) =>
    _constantTimeEquals(utf8.encode(a), utf8.encode(b));

bool _constantTimeEquals(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a[i] ^ b[i];
  }
  return diff == 0;
}

String sha256Hex(String input) =>
    sha256.convert(utf8.encode(input)).toString();

/// Random opaque token (refresh tokens, invites, link codes).
String randomToken([int bytes = 32]) {
  final r = Random.secure();
  final data = Uint8List.fromList(List<int>.generate(bytes, (_) => r.nextInt(256)));
  return base64Url.encode(data).replaceAll('=', '');
}

String randomNumericCode(int digits) {
  final r = Random.secure();
  return List<int>.generate(digits, (_) => r.nextInt(10)).join();
}

// ---------------------------------------------------------------------------
// JWT HS256 (manual, crypto-based; access tokens only)
// ---------------------------------------------------------------------------

String _b64u(List<int> bytes) =>
    base64Url.encode(bytes).replaceAll('=', '');

String jwtSign(
    Map<String, Object?> claims, String secret, Duration ttl, DateTime now) {
  final header = _b64u(utf8.encode(jsonEncode({'typ': 'JWT', 'alg': 'HS256'})));
  final payload = Map<String, Object?>.from(claims)
    ..['iat'] = now.millisecondsSinceEpoch ~/ 1000
    ..['exp'] = now.add(ttl).millisecondsSinceEpoch ~/ 1000;
  final body = _b64u(utf8.encode(jsonEncode(payload)));
  final sig = _b64u(_hmacSha256(Uint8List.fromList(utf8.encode(secret)),
      Uint8List.fromList(utf8.encode('$header.$body'))));
  return '$header.$body.$sig';
}

/// Returns claims if signature + expiry are valid, else null.
Map<String, Object?>? jwtVerify(String token, String secret, DateTime now) {
  final parts = token.split('.');
  if (parts.length != 3) return null;
  final expected = _b64u(_hmacSha256(Uint8List.fromList(utf8.encode(secret)),
      Uint8List.fromList(utf8.encode('${parts[0]}.${parts[1]}'))));
  if (!_constantTimeEquals(utf8.encode(expected), utf8.encode(parts[2]))) {
    return null;
  }
  Object? decoded;
  try {
    final padded = parts[1] + '=' * ((4 - parts[1].length % 4) % 4);
    decoded = jsonDecode(utf8.decode(base64Url.decode(padded)));
  } catch (_) {
    return null;
  }
  if (decoded is! Map) return null;
  final claims = decoded.map((k, v) => MapEntry(k.toString(), v as Object?));
  final exp = claims['exp'];
  if (exp is int && exp * 1000 <= now.millisecondsSinceEpoch) return null;
  return claims;
}

/// Simple fixed-window rate limiter (single-process; the API is one container).
class RateLimiter {
  final int maxAttempts;
  final Duration window;
  final Map<String, List<DateTime>> _hits = {};

  RateLimiter({this.maxAttempts = 10, this.window = const Duration(minutes: 5)});

  bool allow(String key, DateTime now) {
    final cutoff = now.subtract(window);
    // Forget idle keys so made-up ones cannot grow the map without limit.
    if (_hits.length > 1000) {
      _hits.removeWhere((_, hits) => hits.isEmpty || hits.last.isBefore(cutoff));
    }
    final list = (_hits[key] ?? []).where((t) => t.isAfter(cutoff)).toList();
    if (list.length >= maxAttempts) {
      _hits[key] = list;
      return false;
    }
    list.add(now);
    _hits[key] = list;
    return true;
  }

  void reset(String key) => _hits.remove(key);
}
