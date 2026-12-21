import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'web_store_stub.dart' if (dart.library.js_interop) 'web_store.dart';

class CachedPayload {
  final Object? data;
  final DateTime fetchedAt;
  const CachedPayload(this.data, this.fetchedAt);
}

/// File-backed offline cache + mutation queue (task 1.9b).
/// Deliberately dependency-light (JSON files in the app-support directory)
/// instead of a codegen ORM: payloads are the API's own JSON, so cached
/// reads render identically to live ones.
class OfflineCache {
  final Directory? _overrideDir;
  Directory? _dir;

  OfflineCache({this._overrideDir});

  Future<Directory> _directory() async {
    if (_dir != null) return _dir!;
    final base = _overrideDir ?? await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/homeops_cache');
    if (!await dir.exists()) await dir.create(recursive: true);
    _dir = dir;
    return dir;
  }

  Future<File> _file(String key) async {
    final dir = await _directory();
    final safe = key.replaceAll(RegExp(r'[^A-Za-z0-9_.-]'), '_');
    return File('${dir.path}/$safe.json');
  }

  static const _webPrefix = 'homeops.';

  Future<void> save(String key, Object? data) async {
    final payload = jsonEncode({
      'fetched_at': DateTime.now().toUtc().toIso8601String(),
      'data': data,
    });
    if (kIsWeb) {
      try {
        webWrite('$_webPrefix$key', payload);
      } catch (_) {
        // Storage is full or blocked: the app works, just without a cache.
      }
      return;
    }
    final f = await _file(key);
    await f.writeAsString(payload);
  }

  Future<CachedPayload?> read(String key) async {
    try {
      final String text;
      if (kIsWeb) {
        final stored = webRead('$_webPrefix$key');
        if (stored == null) return null;
        text = stored;
      } else {
        final f = await _file(key);
        if (!await f.exists()) return null;
        text = await f.readAsString();
      }
      final decoded = jsonDecode(text) as Map<String, dynamic>;
      return CachedPayload(
        decoded['data'],
        DateTime.tryParse(decoded['fetched_at'].toString()) ?? DateTime.now(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Removes everything tied to the signed-in account (cached pages and
  /// queued changes). Device settings and the update check survive.
  Future<void> clearUserData() async {
    const keep = {'settings.json', 'update_check.json', 'sync_settings.json', 'pairing.json'};
    if (kIsWeb) {
      for (final key in webKeys()) {
        if (key.startsWith(_webPrefix) &&
            !keep.contains('${key.substring(_webPrefix.length)}.json')) {
          webRemove(key);
        }
      }
      return;
    }
    try {
      await for (final f in (await _directory()).list()) {
        if (f is File && !keep.contains(f.uri.pathSegments.last)) {
          await f.delete();
        }
      }
    } catch (_) {
      // Best-effort: no cache directory means nothing to clear.
    }
  }

  // ---- queued stock adjustments ----

  Future<List<Map<String, dynamic>>> loadQueue() async {
    final cached = await read('_queue');
    if (cached?.data is List) {
      return (cached!.data as List)
          .whereType<Map>()
          .map((e) => e.cast<String, dynamic>())
          .toList();
    }
    return [];
  }

  Future<void> saveQueue(List<Map<String, dynamic>> ops) => save('_queue', ops);

  Future<void> enqueue(Map<String, dynamic> op) async {
    final q = await loadQueue();
    q.add(op);
    await saveQueue(q);
  }

  Future<void> removeOp(String clientOpId) async {
    final q = await loadQueue();
    q.removeWhere((o) => o['client_op_id'] == clientOpId);
    await saveQueue(q);
  }

  static String newOpId() {
    final r = Random.secure();
    String hex(int n) =>
        List<int>.generate(n, (_) => r.nextInt(16)).map((v) => v.toRadixString(16)).join();
    return '${hex(8)}-${hex(4)}-4${hex(3)}-${hex(4)}-${hex(12)}';
  }
}
