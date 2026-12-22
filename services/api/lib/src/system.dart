import 'dart:convert';
import 'dart:io';

import 'package:postgres/postgres.dart' show ServerException;
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

/// The `schema` the host scripts in `infra/host` write. Older files are still
/// shown, with a note to run the installer again.
const hostSchema = 1;

/// The cleanups the host runner knows (infra/host/homeops-upkeep). The app
/// names one of these; it never sends a path or an argument.
const cleanupActions = {'docker_leftovers', 'packages', 'logs', 'old_snaps', 'scan'};

/// A request with no answer after this long means the runner is not there.
const jobTimeout = Duration(minutes: 15);

const _maxReport = 2 * 1024 * 1024;

/// A report file the host scripts wrote, or null when it is missing or unreadable.
Map<String, Object?>? readReport(String dir, String name) {
  try {
    final file = File('$dir/$name');
    if (file.lengthSync() > _maxReport) return null;
    final j = jsonDecode(file.readAsStringSync());
    return j is Map ? j.cast<String, Object?>() : null;
  } on FileSystemException {
    return null;
  } on FormatException {
    return null;
  }
}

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

  Map<String, Object?>? _report(String name) => readReport(config.hostStateDir, name);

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
      'jobs': await _jobs(),
    });
  }

  /// GET /server/network — this server's place on the tailnet, as the host
  /// script saw it. Every member sees the server itself; the paired devices
  /// (names, addresses, last seen) are for admins only, like `/devices?all=1`.
  Future<Response> network(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final admin = await auth.memberRole(hid, user.id) == 'admin';
    final report = _report('tailnet.json');
    final peers = _list(report?['peers']).whereType<Map>().toList();
    final updated = asDateTime(report?['updated_at']);
    // No server card unless the sidecar answered: not running or silent.
    final server = report == null || report['state'] == 'not running' || report['state'] == 'unknown'
        ? null
        : {
            for (final k in const [
              'name', 'dns_name', 'ips', 'online', 'os', 'version', 'key_expiry',
              'tailnet', 'magic_dns', 'https', 'health', 'offline_since'
            ])
              k: report[k],
          };
    return jsonOk({
      'installed': report != null,
      // Scripts from before this page: the system report is there, this is not.
      'outdated': report == null && _report('system.json') != null,
      'updated_at': report?['updated_at'],
      'stale': updated != null && DateTime.now().toUtc().difference(updated) > const Duration(minutes: 5),
      // not running: the sidecar is off (`--profile anywhere` not started)
      'state': report?['state'],
      'server': server,
      'tailnet_url': config.serverTailnetHost.isEmpty ? null : 'https://${config.serverTailnetHost}',
      'lan_url': config.serverLanUrl.isEmpty ? null : config.serverLanUrl,
      'device_count': peers.length,
      'devices_online': peers.where((p) => p['online'] == true).length,
      'devices': admin ? peers : null,
    });
  }

  /// Picks up the runner's answers, gives up on silent requests, and returns
  /// the latest jobs, newest first.
  Future<List<Map<String, Object?>>> _jobs() async {
    final now = DateTime.now().toUtc();
    final open = await db.query(
        "SELECT id, created_at FROM host_jobs WHERE status='requested'");
    for (final job in open) {
      final id = job['id'].toString();
      final result = _report('results/$id.json');
      final status = result?['status'];
      if (result != null && (status == 'succeeded' || status == 'failed')) {
        await db.query('''
          UPDATE host_jobs SET status=@s, freed_bytes=@f, detail=@d, finished_at=@now
          WHERE id=@id::uuid AND status='requested'
        ''', {
          's': status,
          'f': asInt(result['freed_bytes']),
          'd': result['detail'] is String ? result['detail'] : null,
          'now': now,
          'id': id,
        });
      } else if (now.difference(asDateTime(job['created_at'])!) > jobTimeout) {
        await db.query('''
          UPDATE host_jobs SET status='failed', finished_at=@now,
            detail='The server did not answer. Run the installer on the server again.'
          WHERE id=@id::uuid AND status='requested'
        ''', {'now': now, 'id': id});
      }
    }
    await db.query('''
      DELETE FROM host_jobs WHERE id IN
        (SELECT id FROM host_jobs ORDER BY created_at DESC OFFSET 100)
    ''');
    final rows = await db.query('''
      SELECT j.id, j.action, j.status, j.freed_bytes, j.detail, j.created_at, j.finished_at,
             u.display_name AS actor
      FROM host_jobs j LEFT JOIN users u ON u.id = j.actor_id
      WHERE j.action <> 'scan' OR j.status = 'requested'
      ORDER BY j.created_at DESC LIMIT 20
    ''');
    return [
      for (final r in rows)
        {
          'id': r['id'].toString(),
          'action': r['action'],
          'status': r['status'],
          'freed_bytes': asInt(r['freed_bytes']),
          'detail': r['detail'],
          'actor': r['actor'],
          'created_at': asDateTime(r['created_at'])?.toUtc().toIso8601String(),
          'finished_at': asDateTime(r['finished_at'])?.toUtc().toIso8601String(),
        }
    ];
  }

  /// POST /server/cleanup {actions, confirm:true}. Each action becomes a job
  /// and a request file that the root runner on the host picks up.
  Future<Response> cleanup(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final b = await readJsonBody(req);
    if (b['confirm'] != true) {
      throw ApiException.unprocessable('confirm:true is required', {'confirm': 'required'});
    }
    final raw = b['actions'];
    if (raw is! List || raw.isEmpty || raw.length > cleanupActions.length) {
      throw ApiException.unprocessable('actions must be a list', {'actions': 'invalid'});
    }
    final actions = <String>[];
    for (final a in raw) {
      if (a is! String || !cleanupActions.contains(a)) {
        throw ApiException.unprocessable('unknown action', {'actions': 'unknown'});
      }
      if (!actions.contains(a)) actions.add(a);
    }
    if (_report('system.json') == null) {
      throw const ApiException(503, 'host_script_missing',
          'The server scripts are not installed. Run the installer on the server.');
    }
    await _jobs(); // closes finished jobs, so they do not count as running

    final host = await db.queryOne(
        'SELECT id FROM server_hosts ORDER BY agent_last_seen_at DESC NULLS LAST LIMIT 1');
    final List<Map<String, Object?>> jobs;
    try {
      jobs = await db.transaction((tx) async => [
            for (final action in actions)
              (await tx.queryOne('''
                INSERT INTO host_jobs(host_id, action, actor_id) VALUES (@h::uuid, @a, @u::uuid)
                RETURNING id, action, status, created_at
              ''', {'h': host?['id']?.toString(), 'a': action, 'u': user.id}))!
          ]);
    } on ServerException catch (e) {
      if (e.code == '23505') {
        throw ApiException.conflict('That cleanup is already running');
      }
      rethrow;
    }
    for (final job in jobs) {
      final id = job['id'].toString();
      try {
        File('${config.hostRequestsDir}/$id')
            .writeAsStringSync(job['action'].toString(), flush: true);
      } on FileSystemException {
        await db.query(
            "UPDATE host_jobs SET status='failed', finished_at=now(), detail='Could not reach the server scripts.' WHERE id=@id::uuid",
            {'id': id});
        throw const ApiException(503, 'host_script_missing',
            'The server scripts are not installed. Run the installer on the server.');
      }
      await audit(db, hid, user.id, 'server_cleanup', id, 'requested', {'action': job['action']});
    }
    return jobJson(jobs, status: 202);
  }

  Response jobJson(List<Map<String, Object?>> jobs, {int status = 200}) => jsonOk({
        'jobs': [
          for (final j in jobs)
            {'id': j['id'].toString(), 'action': j['action'], 'status': j['status']}
        ]
      }, status: status);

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
