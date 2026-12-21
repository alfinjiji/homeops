import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'helpers.dart';

/// The `schema` the host scripts in `infra/host` write. Older files are still
/// shown, with a note to run the installer again.
const hostSchema = 1;

/// The latest process list the health agent sent. Kept in memory only: it is
/// out of date within seconds and is not worth storing.
class ProcessStore {
  List<Map<String, Object?>>? _list;
  DateTime? _at;

  void put(Object? raw, DateTime now) {
    if (raw is! List) return;
    String text(Object? v) {
      final s = v is String ? v : '';
      return s.length > 64 ? s.substring(0, 64) : s;
    }

    _list = [
      for (final p in raw.take(40))
        if (p is Map && p['pid'] is int)
          {
            'pid': p['pid'],
            'name': text(p['name']),
            'user': text(p['user']),
            'cpu_pct': p['cpu_pct'] is num ? p['cpu_pct'] : 0,
            'rss_bytes': p['rss_bytes'] is int ? p['rss_bytes'] : 0,
          }
    ];
    _at = now;
  }

  /// Null when no agent has reported in the last two minutes.
  List<Map<String, Object?>>? latest(DateTime now) =>
      _at != null && now.difference(_at!) < const Duration(minutes: 2) ? _list : null;
}

/// Server → System and Tasks: what the root scripts on the host wrote into the
/// folder mounted here, read-only.
class SystemHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final ProcessStore processes;
  SystemHandler(this.db, this.config, this.auth, this.processes);

  static const _maxReport = 2 * 1024 * 1024;

  /// A report file, or null when it is missing or unreadable.
  Map<String, Object?>? _report(String name) {
    try {
      final file = File('${config.hostStateDir}/$name');
      if (file.lengthSync() > _maxReport) return null;
      final j = jsonDecode(file.readAsStringSync());
      return j is Map ? j.cast<String, Object?>() : null;
    } on FileSystemException {
      return null;
    } on FormatException {
      return null;
    }
  }

  static List<Object?> _list(Object? v) => v is List ? v : const [];

  static bool _old(Map<String, Object?>? report) =>
      report != null && (asInt(report['schema']) ?? 0) < hostSchema;

  Future<Response> system(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null);
    final report = _report('system.json');
    final scan = _report('scan.json');
    final drive = scan?['drive'];
    return jsonOk({
      'installed': report != null,
      'outdated': _old(report) || _old(scan),
      'updated_at': report?['updated_at'],
      'specs': report?['specs'] is Map ? report!['specs'] : null,
      'drive': drive is Map ? {...drive.cast<String, Object?>(), 'scanned_at': scan!['updated_at']} : null,
      'advice': _list(scan?['advice']),
      'cleanup': _list(scan?['cleanup']),
      'jobs': <Object?>[],
    });
  }

  Future<Response> tasks(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null, adminOnly: true);
    final report = _report('system.json');
    return jsonOk({
      'installed': report != null,
      'outdated': _old(report),
      'updated_at': report?['updated_at'],
      'processes': processes.latest(DateTime.now().toUtc()),
      'services': _list(report?['services']),
      'timers': _list(report?['timers']),
      'cron': _list(report?['cron']),
    });
  }
}
