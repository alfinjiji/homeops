import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'system.dart' show readReport;

/// What the host updater (infra/host/homeops-update) understands. The app
/// names one of these; it never sends a path, a branch or an argument.
const updateActions = {'check', 'apply', 'rollback'};

/// A run that says "running" for longer than this was cut off.
const updateStale = Duration(hours: 4);

/// A random version-4 UUID: the request's file name and the run's id.
String newRequestId([Random? rng]) {
  final r = rng ?? Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// Server → Updates (admins only): is a newer HomeOps available, and a button
/// that has the root helper on the host fetch, rebuild and restart it.
class ServerUpdateHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final DateTime Function() clock;
  ServerUpdateHandler(this.db, this.config, this.auth, {DateTime Function()? clock})
      : clock = clock ?? DateTime.now;

  Map<String, Object?>? _report(String name) => readReport(config.hostStateDir, name);

  /// The latest run; a "running" one that is long overdue reads as failed.
  Map<String, Object?>? _status() {
    final s = _report('update-status.json');
    if (s == null || s['state'] != 'running') return s;
    final started = asDateTime(s['started_at']);
    if (started != null && clock().toUtc().difference(started) > updateStale) {
      return {...s, 'state': 'failed', 'error': 'This run never finished.'};
    }
    return s;
  }

  Future<Response> read(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null, adminOnly: true);
    final helper = _report('update-helper.json');
    final history = readReportList(config.hostStateDir, 'update-history.json');
    return jsonOk({
      'installed': helper != null,
      'outdated': helper != null && (asInt(helper['schema']) ?? 0) < 1,
      'branch': helper?['branch'],
      'check': _report('update-check.json'),
      'status': _status(),
      'history': history.take(10).toList(),
    });
  }

  /// POST /server/update {action, confirm}. `check` only looks; `apply` and
  /// `rollback` change the running server and need `confirm: true`.
  Future<Response> request(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final b = await readJsonBody(req);
    final action = b['action'];
    if (action is! String || !updateActions.contains(action)) {
      throw ApiException.unprocessable('unknown action', {'action': 'unknown'});
    }
    if (action != 'check' && b['confirm'] != true) {
      throw ApiException.unprocessable('confirm:true is required', {'confirm': 'required'});
    }
    if (_report('update-helper.json') == null) {
      throw const ApiException(503, 'host_script_missing',
          'The update helper is not installed. Run the installer on the server.');
    }
    if (_status()?['state'] == 'running') {
      throw ApiException.conflict('An update is already running');
    }
    final id = newRequestId();
    try {
      File('${config.hostUpdateRequestsDir}/$id').writeAsStringSync(action, flush: true);
    } on FileSystemException {
      throw const ApiException(503, 'host_script_missing',
          'Could not reach the update helper. Run the installer on the server again.');
    }
    await audit(db, hid, user.id, 'server_update', id, 'requested', {'action': action});
    return jsonOk({'id': id, 'action': action}, status: 202);
  }
}

/// A JSON array file the host wrote, or an empty list.
List<Map<String, Object?>> readReportList(String dir, String name) {
  try {
    final file = File('$dir/$name');
    if (file.lengthSync() > 512 * 1024) return const [];
    final j = jsonDecode(file.readAsStringSync());
    return j is List ? [for (final e in j) if (e is Map) e.cast<String, Object?>()] : const [];
  } on FileSystemException {
    return const [];
  } on FormatException {
    return const [];
  }
}
