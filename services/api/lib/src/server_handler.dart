import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'docker_client.dart';
import 'errors.dart';
import 'helpers.dart';

class HomeServerHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final DockerClient docker;
  HomeServerHandler(this.db, this.config, this.auth, this.docker);

  DateTime _now() => DateTime.now().toUtc();

  Map<String, Object?> _serviceJson(Map<String, Object?> r, DateTime now) {
    final snap = asDateTime(r['snapshot_at']);
    final stale = snap == null || now.difference(snap).inSeconds > 90;
    return {
      'id': r['id'].toString(),
      'host_id': r['host_id'].toString(),
      'host_name': r['host_name'],
      'compose_project': r['compose_project'],
      'service_name': r['service_name'],
      'container_name': r['container_name'],
      'image': r['image'],
      'status': r['status'],
      'health': r['health'],
      'cpu_percent': asDouble(r['cpu_percent']),
      'mem_bytes': asInt(r['mem_bytes']),
      'snapshot_at': snap?.toIso8601String(),
      'stale': stale,
    };
  }

  Future<Response> hosts(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null);
    final now = _now();
    final rows = await db.query('''
      SELECT h.*, max(s.snapshot_at) AS last_snapshot
      FROM server_hosts h
      LEFT JOIN server_services s ON s.host_id = h.id
      GROUP BY h.id ORDER BY h.hostname
    ''');
    return jsonOk({
      'items': rows.map((r) {
        final snap = asDateTime(r['last_snapshot']);
        return {
          'id': r['id'].toString(),
          'name': r['name'],
          'hostname': r['hostname'],
          'agent_last_seen_at':
              asDateTime(r['agent_last_seen_at'])?.toIso8601String(),
          'last_snapshot_at': snap?.toIso8601String(),
          'stale': snap == null || now.difference(snap).inSeconds > 90,
        };
      }).toList()
    });
  }

  Future<Response> services(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null);
    final now = _now();
    final hostFilter = req.url.queryParameters['host_id'] ??
        req.url.queryParameters['host'];
    final isUuid = hostFilter != null &&
        RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(hostFilter);
    final rows = await db.query('''
      SELECT s.*, h.hostname AS host_name
      FROM server_services s JOIN server_hosts h ON h.id = s.host_id
      ${hostFilter == null ? '' : isUuid ? 'WHERE s.host_id=@hf::uuid' : 'WHERE h.hostname=@hf'}
      ORDER BY h.hostname, s.service_name
    ''', hostFilter == null ? const {} : {'hf': hostFilter});
    return jsonOk({
      'items': [
        for (final r in rows)
          {..._serviceJson(r, now), 'actionable': _allowed(r['compose_project'].toString(), r['service_name'].toString())}
      ],
      'generated_at': now.toIso8601String(),
    });
  }

  /// Allow-list entries name the plain service, even when stored qualified.
  String _plain(String project, String service) =>
      service.startsWith('$project/') ? service.substring(project.length + 1) : service;

  bool _allowed(String project, String service) =>
      dockerAllowListAllows(config.dockerAllowList, project, _plain(project, service));

  Future<Response> action(Request req, AuthUser user, String serviceParam,
      String actionName) async {
    if (!{'start', 'stop', 'restart'}.contains(actionName)) {
      throw ApiException.notFound('unknown action');
    }
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final b = req.contentLength == 0
        ? <String, Object?>{}
        : await readJsonBody(req);
    if (b['confirm'] != true) {
      throw ApiException.unprocessable('confirm:true is required', {
        'confirm': 'required'
      });
    }
    final svc = await db.queryOne('''
      SELECT s.*, h.hostname AS host_name FROM server_services s
      JOIN server_hosts h ON h.id = s.host_id
      WHERE s.service_name=@p OR s.container_name=@p OR s.id::text=@p
      ORDER BY s.snapshot_at DESC LIMIT 1
    ''', {'p': serviceParam});
    if (svc == null) throw ApiException.notFound('service not found');
    final project = svc['compose_project'].toString();
    final service = svc['service_name'].toString();
    if (!_allowed(project, service)) {
      throw ApiException.unprocessable('service is not on the allow-list');
    }
    final target = (svc['container_name'] as String?) ?? service;
    final actionRow = await db.queryOne('''
      INSERT INTO server_actions(host_id, service_name, action, actor_id, status)
      VALUES (@h,@s,@a,@by,'requested') RETURNING id
    ''', {
      'h': svc['host_id'].toString(),
      's': service,
      'a': actionName,
      'by': user.id,
    });
    final actionId = actionRow!['id'].toString();
    try {
      switch (actionName) {
        case 'start':
          await docker.start(target);
        case 'stop':
          await docker.stop(target);
        case 'restart':
          await docker.restart(target);
      }
      await db.query('''
        UPDATE server_actions SET status='succeeded', finished_at=@now WHERE id=@id
      ''', {'now': _now(), 'id': actionId});
      await audit(db, hid, user.id, 'server_service', svc['id'].toString(), actionName, {
        'project': project,
        'target': target,
      });
      return jsonOk({
        'action': actionName,
        'service_name': service,
        'target': target,
        'status': 'succeeded',
        'action_id': actionId,
      });
    } catch (e) {
      await db.query('''
        UPDATE server_actions SET status='failed', error=@e, finished_at=@now WHERE id=@id
      ''', {'e': '$e', 'now': _now(), 'id': actionId});
      await audit(db, hid, user.id, 'server_service', svc['id'].toString(), '${actionName}_failed', {
        'project': project,
        'target': target,
        'error': '$e',
      });
      throw ApiException(502, 'docker_error', 'docker action failed: $e');
    }
  }
}
