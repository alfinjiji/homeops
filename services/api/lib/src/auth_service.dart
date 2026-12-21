import 'dart:convert';

import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'security.dart';

class AuthUser {
  final String id;
  final String email;
  final String displayName;
  final String? timezone;
  const AuthUser(this.id, this.email, this.displayName, this.timezone);
}

class AuthResult {
  final String accessToken;
  final String refreshToken;
  final AuthUser user;
  final List<Map<String, Object?>> memberships;
  const AuthResult(this.accessToken, this.refreshToken, this.user, this.memberships);

  Map<String, Object?> toJson() => {
        'access_token': accessToken,
        'refresh_token': refreshToken,
        'token_type': 'Bearer',
        'expires_in': 900,
        'user': {
          'id': user.id,
          'email': user.email,
          'display_name': user.displayName,
          'timezone': user.timezone,
        },
        'memberships': memberships,
      };
}

final String _decoyHash = hashPassword(randomToken(16));

class AuthService {
  final Db db;
  final Config config;
  final RateLimiter loginLimiter;

  AuthService(this.db, this.config, {RateLimiter? limiter})
      : loginLimiter = limiter ?? RateLimiter(maxAttempts: 10);

  DateTime _now() => DateTime.now().toUtc();

  Future<List<Map<String, Object?>>> _memberships(String userId) =>
      db.query('''
        SELECT hm.household_id AS id, h.name AS name, hm.role AS role,
               h.timezone AS timezone, h.default_currency AS currency
        FROM household_members hm JOIN households h ON h.id = hm.household_id
        WHERE hm.user_id = @uid ORDER BY hm.created_at
      ''', {'uid': userId});

  String _accessToken(AuthUser u) => jwtSign(
      {'sub': u.id, 'type': 'access'}, config.jwtSecret,
      const Duration(minutes: 15), _now());

  Future<AuthResult> _issueSession(AuthUser u, String familyId, String? device) async {
    final refresh = randomToken(32);
    await db.query('''
      INSERT INTO sessions(user_id, family_id, refresh_token_hash, expires_at, device_label)
      VALUES (@uid, @fam, @hash, @exp, @dev)
    ''', {
      'uid': u.id,
      'fam': familyId,
      'hash': sha256Hex(refresh),
      'exp': _now().add(const Duration(days: 30)),
      'dev': device,
    });
    return AuthResult(_accessToken(u), refresh, u, await _memberships(u.id));
  }

  /// Issues a session for a freshly paired device (the pairing code already
  /// proved the admin approved it). Returns the session family so the device
  /// can be revoked later.
  Future<(AuthResult, String)> issueDeviceSession(
      String userId, String deviceLabel) async {
    final row = await db.queryOne(
        'SELECT id, email, display_name, timezone, is_active FROM users WHERE id = @id',
        {'id': userId});
    if (row == null || row['is_active'] != true) {
      throw ApiException.unauthorized('account inactive');
    }
    final user = AuthUser(row['id'].toString(), row['email'].toString(),
        row['display_name'].toString(), row['timezone'] as String?);
    final family = _uuidFromSeed(randomToken(16));
    return (await _issueSession(user, family, deviceLabel), family);
  }

  Future<AuthResult> login(String email, String password, String ip, {String? device}) async {
    final key = '${email.trim().toLowerCase()}|$ip';
    if (!loginLimiter.allow(key, _now())) throw ApiException.tooManyRequests();
    final row = await db.queryOne(
        'SELECT id, email, display_name, password_hash, timezone, is_active FROM users WHERE email = @e',
        {'e': email.trim()});
    // Generic failure for unknown user / bad password / inactive (no enumeration).
    // An unknown email still costs one hash, so timing does not reveal which
    // addresses have accounts.
    final valid = verifyPassword(password, row?['password_hash'] as String? ?? _decoyHash);
    if (row == null || row['is_active'] != true || !valid) {
      throw ApiException.unauthorized('invalid credentials');
    }
    loginLimiter.reset(key);
    final user = AuthUser(row['id'].toString(), row['email'].toString(),
        row['display_name'].toString(), row['timezone'] as String?);
    final cryptoRandom = randomToken(16);
    final family = _uuidFromSeed(cryptoRandom);
    return _issueSession(user, family, device);
  }

  /// Rotates a refresh token. Reuse of an already-revoked token revokes the
  /// whole family (theft detection, §5).
  Future<AuthResult> refresh(String refreshToken) async {
    final hash = sha256Hex(refreshToken);
    final row = await db.queryOne('''
      SELECT s.id, s.user_id, s.family_id, s.revoked_at, s.expires_at,
             u.email, u.display_name, u.timezone, u.is_active
      FROM sessions s JOIN users u ON u.id = s.user_id
      WHERE s.refresh_token_hash = @h
    ''', {'h': hash});
    if (row == null) throw ApiException.unauthorized('invalid refresh token');
    final family = row['family_id'].toString();
    if (row['revoked_at'] != null) {
      await db.query('UPDATE sessions SET revoked_at = now() WHERE family_id = @f AND revoked_at IS NULL',
          {'f': family});
      throw ApiException.unauthorized('refresh token reuse detected');
    }
    final exp = row['expires_at'] as DateTime?;
    if (exp == null || exp.isBefore(_now())) {
      throw ApiException.unauthorized('refresh token expired');
    }
    if (row['is_active'] != true) throw ApiException.unauthorized('account inactive');
    // Claim the token atomically so two concurrent refreshes cannot both win.
    final claimed = await db.query(
        'UPDATE sessions SET revoked_at = now() WHERE id = @id AND revoked_at IS NULL RETURNING id',
        {'id': row['id'].toString()});
    if (claimed.isEmpty) {
      throw ApiException.unauthorized('refresh token already used');
    }
    final user = AuthUser(row['user_id'].toString(), row['email'].toString(),
        row['display_name'].toString(), row['timezone'] as String?);
    return _issueSession(user, family, null);
  }

  Future<void> logout(String refreshToken) async {
    final row = await db.queryOne(
        'SELECT family_id FROM sessions WHERE refresh_token_hash = @h',
        {'h': sha256Hex(refreshToken)});
    if (row != null) {
      await db.query('UPDATE sessions SET revoked_at = now() WHERE family_id = @f',
          {'f': row['family_id'].toString()});
    }
  }

  /// Verifies an access token and loads the user. Null when invalid/expired.
  Future<AuthUser?> authenticate(String accessToken) async {
    final claims = jwtVerify(accessToken, config.jwtSecret, _now());
    if (claims == null || claims['type'] != 'access') return null;
    final uid = claims['sub']?.toString();
    if (uid == null) return null;
    final row = await db.queryOne(
        'SELECT id, email, display_name, timezone, is_active FROM users WHERE id = @id',
        {'id': uid});
    if (row == null || row['is_active'] != true) return null;
    return AuthUser(row['id'].toString(), row['email'].toString(),
        row['display_name'].toString(), row['timezone'] as String?);
  }

  Future<String?> memberRole(String householdId, String userId) async {
    final row = await db.queryOne(
        'SELECT role FROM household_members WHERE household_id = @h AND user_id = @u',
        {'h': householdId, 'u': userId});
    return row?['role'] as String?;
  }

  Future<String> defaultHouseholdId(String userId) async {
    final row = await db.queryOne(
        'SELECT household_id AS id FROM household_members WHERE user_id = @u ORDER BY created_at LIMIT 1',
        {'u': userId});
    if (row == null) throw ApiException.forbidden('user belongs to no household');
    return row['id'].toString();
  }

  Future<Map<String, Object?>> householdRow(String householdId) async {
    final row = await db.queryOne(
        'SELECT * FROM households WHERE id = @id', {'id': householdId});
    if (row == null) throw ApiException.notFound('household not found');
    return row;
  }

  /// Creates an invite; returns the plaintext code once (hash stored).
  Future<String> createInvite(
      String householdId, String email, String role, String invitedBy) async {
    final existing = await db.queryOne(
        'SELECT id FROM users WHERE email = @e', {'e': email.trim()});
    if (existing != null) throw ApiException.conflict('user with this email already exists');
    final code = randomToken(18);
    await db.query('''
      INSERT INTO invites(household_id, email, code_hash, role, expires_at, invited_by)
      VALUES (@h, @e, @hash, @role, @exp, @by)
    ''', {
      'h': householdId, 'e': email.trim(), 'hash': sha256Hex(code), 'role': role,
      'exp': _now().add(const Duration(hours: 48)), 'by': invitedBy,
    });
    return code;
  }

  Future<AuthResult> acceptInvite(
      String code, String displayName, String password) async {
    final inv = await db.queryOne(
        'SELECT * FROM invites WHERE code_hash = @h', {'h': sha256Hex(code)});
    if (inv == null) throw ApiException.badRequest('invalid invite code');
    if (inv['accepted_at'] != null) throw ApiException.conflict('invite already used');
    final exp = inv['expires_at'] as DateTime?;
    if (exp == null || exp.isBefore(_now())) throw ApiException.gone('invite expired');
    final email = inv['email'].toString();
    final existing = await db.queryOne(
        'SELECT id FROM users WHERE email = @e', {'e': email});
    if (existing != null) throw ApiException.conflict('user with this email already exists');
    if (password.length < 8) {
      throw ApiException.unprocessable('password must be at least 8 characters');
    }
    late final String uid;
    await db.transaction<void>((tx) async {
      final u = await tx.queryOne('''
        INSERT INTO users(email, display_name, password_hash) VALUES (@e,@n,@p)
        RETURNING id
      ''', {'e': email, 'n': displayName, 'p': hashPassword(password)});
      uid = u!['id'].toString();
      await tx.execute('''
        INSERT INTO household_members(household_id, user_id, role) VALUES (@h,@u,@r)
      ''', {'h': inv['household_id'].toString(), 'u': uid, 'r': inv['role'].toString()});
      await tx.execute('UPDATE invites SET accepted_at = now() WHERE id = @id',
          {'id': inv['id'].toString()});
    });
    final user = AuthUser(uid, email, displayName, null);
    return _issueSession(user, _uuidFromSeed(randomToken(16)), null);
  }

  /// Operator password reset (CLI only — there is intentionally no in-app
  /// reset flow). Revokes all of the user's sessions so old refresh tokens
  /// die with the old password. Returns false when the email is unknown.
  Future<bool> resetPassword(String email, String newPassword) async {
    if (newPassword.length < 8) {
      throw ApiException.unprocessable('password must be at least 8 characters');
    }
    final user = await db.queryOne(
        'SELECT id FROM users WHERE email=@e', {'e': email.trim()});
    if (user == null) return false;
    final uid = user['id'].toString();
    await db.transaction<void>((tx) async {
      await tx.execute('UPDATE users SET password_hash=@p WHERE id=@u',
          {'p': hashPassword(newPassword), 'u': uid});
      await tx.execute(
          'UPDATE sessions SET revoked_at=now() WHERE user_id=@u AND revoked_at IS NULL',
          {'u': uid});
    });
    return true;
  }

  /// Own-profile payload for GET /auth/me.
  Future<Map<String, Object?>?> profileOf(String userId) async {
    final row = await db.queryOne('''
      SELECT id, email, display_name, timezone, is_active, created_at
      FROM users WHERE id=@id
    ''', {'id': userId});
    if (row == null) return null;
    return {
      ...userPublicJson(row),
      'created_at': asDateTimeString(row['created_at']),
      'memberships': await _memberships(userId),
    };
  }

  Future<String> _passwordHashOf(String userId) async {
    final row = await db.queryOne(
        'SELECT password_hash FROM users WHERE id=@id', {'id': userId});
    if (row == null) throw ApiException.notFound('user not found');
    return row['password_hash'].toString();
  }

  /// Self-service password change: verifies the current password, then
  /// revokes every session (all devices must log in again).
  Future<void> changePassword(
      String userId, String current, String newPassword) async {
    if (newPassword.length < 8) {
      throw ApiException.unprocessable('password must be at least 8 characters');
    }
    if (!verifyPassword(current, await _passwordHashOf(userId))) {
      throw ApiException.unauthorized('current password is incorrect');
    }
    await db.transaction<void>((tx) async {
      await tx.execute('UPDATE users SET password_hash=@p WHERE id=@u',
          {'p': hashPassword(newPassword), 'u': userId});
      await tx.execute(
          'UPDATE sessions SET revoked_at=now() WHERE user_id=@u AND revoked_at IS NULL',
          {'u': userId});
    });
  }

  /// Self-service email change: verifies the current password, enforces
  /// uniqueness, then revokes every session.
  Future<void> changeEmail(
      String userId, String currentPassword, String newEmailRaw) async {
    final email = newEmailRaw.trim();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      throw ApiException.unprocessable('new_email must be a valid email address');
    }
    if (!verifyPassword(currentPassword, await _passwordHashOf(userId))) {
      throw ApiException.unauthorized('current password is incorrect');
    }
    final existing = await db.queryOne(
        'SELECT id FROM users WHERE email=@e AND id<>@u', {'e': email, 'u': userId});
    if (existing != null) {
      throw ApiException.conflict('email already in use');
    }
    await db.transaction<void>((tx) async {
      await tx.execute('UPDATE users SET email=@e WHERE id=@u',
          {'e': email, 'u': userId});
      await tx.execute(
          'UPDATE sessions SET revoked_at=now() WHERE user_id=@u AND revoked_at IS NULL',
          {'u': userId});
    });
  }

  Future<void> updateDisplayName(String userId, String nameRaw) async {
    final name = nameRaw.trim();
    if (name.isEmpty || name.length > 80) {
      throw ApiException.unprocessable('display_name must be 1..80 characters');
    }
    await db.query('UPDATE users SET display_name=@n WHERE id=@u',
        {'n': name, 'u': userId});
  }

  /// First-run bootstrap: creates household + admin when no users exist.
  /// Returns true when a bootstrap happened. Called by bin/server.dart and
  /// bin/bootstrap_admin.dart.
  Future<bool> bootstrapIfEmpty({
    required String email,
    required String password,
    required String displayName,
    required String timezone,
    required String currency,
  }) async {
    final count = await db.queryOne('SELECT count(*) AS c FROM users');
    final n = int.tryParse('${count?['c']}') ?? 0;
    if (n > 0) return false;
    await db.transaction<void>((tx) async {
      final h = await tx.queryOne('''
        INSERT INTO households(name, timezone, default_currency) VALUES (@n,@tz,@cur)
        RETURNING id
      ''', {'n': 'Home', 'tz': timezone, 'cur': currency});
      final hid = h!['id'].toString();
      final u = await tx.queryOne('''
        INSERT INTO users(email, display_name, password_hash) VALUES (@e,@n,@p)
        RETURNING id
      ''', {'e': email.trim(), 'n': displayName, 'p': hashPassword(password)});
      await tx.execute('''
        INSERT INTO household_members(household_id, user_id, role) VALUES (@h,@u,'admin')
      ''', {'h': hid, 'u': u!['id'].toString()});
      const billCats = ['Electricity', 'Waste management', 'Water', 'Internet', 'Insurance', 'Other'];
      const groceryCats = ['Food', 'Household', 'Other'];
      var order = 0;
      for (final c in billCats) {
        await tx.execute('''
          INSERT INTO categories(household_id, kind, name, sort_order) VALUES (@h,'bill',@n,@o)
        ''', {'h': hid, 'n': c, 'o': order++});
      }
      order = 0;
      for (final c in groceryCats) {
        await tx.execute('''
          INSERT INTO categories(household_id, kind, name, sort_order) VALUES (@h,'grocery',@n,@o)
        ''', {'h': hid, 'n': c, 'o': order++});
      }
    });
    return true;
  }
}

/// Derives a uuid-shaped string from random token bytes (PG uuid columns
/// accept the canonical text form; uniqueness comes from the random source).
String _uuidFromSeed(String seed) {
  final h = sha256Hex(seed);
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-4${h.substring(13, 16)}'
      '-${h.substring(16, 20)}-${h.substring(20, 32)}';
}

String? asDateTimeString(Object? v) => v is DateTime ? v.toIso8601String() : v?.toString();

Map<String, Object?> userPublicJson(Map<String, Object?> r) => {
      'id': r['id'].toString(),
      'email': r['email'].toString(),
      'display_name': r['display_name'].toString(),
      'timezone': r['timezone'],
      'is_active': r['is_active'] == true,
      'telegram_linked': r['telegram_chat_id'] != null,
    };

String debugJson(Object? v) => jsonEncode(v);
