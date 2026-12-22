import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'web_store_stub.dart' if (dart.library.js_interop) 'web_store.dart';

/// Where the terminal keeps what it remembers. Everything is optional: a store
/// that fails (a locked or missing keyring, say) acts as if nothing was saved.
abstract class SecretStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<List<String>> keys();
}

/// The platform keychain or keyring (Android Keystore, iOS and macOS Keychain,
/// libsecret on Linux, Credential Locker on Windows).
class SecureSecretStore implements SecretStore {
  final FlutterSecureStorage _s;
  SecureSecretStore([FlutterSecureStorage? storage])
    : _s = storage ?? const FlutterSecureStorage();
  @override
  Future<String?> read(String key) => _s.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _s.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _s.delete(key: key);
  @override
  Future<List<String>> keys() async => (await _s.readAll()).keys.toList();
}

/// The browser has no keyring, so this is plain site storage. The terminal
/// never puts a password in it (see [TerminalLoginStore.canSavePassword]).
class WebSecretStore implements SecretStore {
  @override
  Future<String?> read(String key) async => webRead(key);
  @override
  Future<void> write(String key, String value) async => webWrite(key, value);
  @override
  Future<void> delete(String key) async => webRemove(key);
  @override
  Future<List<String>> keys() async => webKeys();
}

class MemorySecretStore implements SecretStore {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
  @override
  Future<List<String>> keys() async => values.keys.toList();
}

class SavedLogin {
  final String username;

  /// Null unless the person chose to remember it on this device.
  final String? password;
  const SavedLogin(this.username, [this.password]);
}

/// What the terminal remembers on this device: the SSH username per HomeOps
/// server, optionally the password (native apps only, in the OS keyring), the
/// font size and the last tab layout. A password is never kept on the web and
/// is deleted when the person signs out of HomeOps.
class TerminalLoginStore {
  final SecretStore _store;

  /// False on the web, where there is no secure place for a password.
  final bool canSavePassword;

  TerminalLoginStore({SecretStore? store, bool? canSavePassword})
    : _store = store ?? (kIsWeb ? WebSecretStore() : SecureSecretStore()),
      canSavePassword = canSavePassword ?? !kIsWeb;

  static const _prefix = 'homeops_terminal.';
  static String _login(String server) => '${_prefix}login.$server';
  static String _layout(String server) => '${_prefix}layout.$server';
  static const _font = '${_prefix}font';

  Future<T?> _safe<T>(Future<T> Function() run) async {
    try {
      return await run();
    } catch (_) {
      return null;
    }
  }

  Future<SavedLogin?> readLogin(String server) async {
    final raw = await _safe<String?>(() => _store.read(_login(server)));
    if (raw == null) return null;
    try {
      final j = jsonDecode(raw);
      if (j is! Map ||
          j['username'] is! String ||
          (j['username'] as String).isEmpty) {
        return null;
      }
      final pw = j['password'];
      return SavedLogin(
        j['username'] as String,
        canSavePassword && pw is String && pw.isNotEmpty ? pw : null,
      );
    } catch (_) {
      return null;
    }
  }

  /// Remembers the username, and the password only when [password] is given
  /// and this platform may keep one. Returns false when nothing could be saved.
  Future<bool> saveLogin(
    String server,
    String username, {
    String? password,
  }) async {
    final keep = canSavePassword && password != null && password.isNotEmpty;
    final ok = await _safe(() async {
      await _store.write(
        _login(server),
        jsonEncode({'username': username, if (keep) 'password': password}),
      );
      return true;
    });
    return ok ?? false;
  }

  /// Deletes the saved password but keeps the username.
  Future<void> forgetPassword(String server) async {
    final saved = await readLogin(server);
    if (saved != null) await saveLogin(server, saved.username);
  }

  /// Deletes the saved username and password for this server.
  Future<void> forgetLogin(String server) async {
    await _safe(() => _store.delete(_login(server)));
  }

  Future<double?> readFontSize() async {
    final v = double.tryParse(
      await _safe<String?>(() => _store.read(_font)) ?? '',
    );
    return v?.clamp(8, 32).toDouble();
  }

  Future<void> saveFontSize(double size) async {
    await _safe(() => _store.write(_font, size.toStringAsFixed(1)));
  }

  /// The last tab layout as JSON (shapes only, no secrets).
  Future<String?> readLayout(String server) =>
      _safe<String?>(() => _store.read(_layout(server)));

  Future<void> saveLayout(String server, String json) async {
    await _safe(() => _store.write(_layout(server), json));
  }

  Future<void> clearLayout(String server) async {
    await _safe(() => _store.delete(_layout(server)));
  }

  /// Everything the terminal remembers, for every server. Called on sign-out.
  Future<void> forgetAll() async {
    final keys = await _safe(_store.keys) ?? const <String>[];
    for (final k in keys.where((k) => k.startsWith(_prefix))) {
      await _safe(() => _store.delete(k));
    }
  }
}
