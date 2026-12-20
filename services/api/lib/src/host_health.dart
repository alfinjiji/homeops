import 'dart:convert';

import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'security.dart';

const hostStaleAfter = Duration(seconds: 180);

double? _num(Object? v) => v is num ? v.toDouble() : null;
int? _int(Object? v) => v is num ? v.toInt() : null;

/// Battery health: what the pack holds now versus what it held new.
double? batteryHealthPct(Map<String, Object?>? b) {
  if (b == null) return null;
  final full = _num(b['energy_full_wh']);
  final design = _num(b['energy_design_wh']);
  if (full == null || design == null || design <= 0) return null;
  return double.parse((full / design * 100).clamp(0, 100).toStringAsFixed(1));
}

Map<String, Object?>? _jsonMap(Object? v) {
  if (v is Map) return v.map((k, val) => MapEntry(k.toString(), val as Object?));
  if (v is String && v.isNotEmpty) {
    final d = jsonDecode(v);
    if (d is Map) return d.map((k, val) => MapEntry(k.toString(), val as Object?));
  }
  return null;
}

List<Object?>? _jsonList(Object? v) {
  if (v is List) return v;
  if (v is String && v.isNotEmpty) {
    final d = jsonDecode(v);
    if (d is List) return d;
  }
  return null;
}

class HostHealthHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  HostHealthHandler(this.db, this.config, this.auth);

  /// POST /agent/samples — the host agent pushes one sample a minute.
  /// Authenticated by AGENT_TOKEN, not a user session.
  Future<Response> ingest(Request req) async {
    final token = config.agentToken;
    final header = req.headers['authorization'] ?? '';
    if (token == null || token.isEmpty || !header.startsWith('Bearer ') ||
        !constantTimeEquals(header.substring(7).trim(), token)) {
      throw ApiException.unauthorized('invalid agent token');
    }
    final b = await readJsonBody(req);
    final hostname = reqString(b, 'hostname');
    final now = DateTime.now().toUtc();
    final host = await db.queryOne('''
      INSERT INTO server_hosts(name, hostname, agent_last_seen_at) VALUES (@n, @n, @now)
      ON CONFLICT (hostname) DO UPDATE SET agent_last_seen_at=@now, updated_at=now()
      RETURNING id
    ''', {'n': hostname, 'now': now});
    final battery = b['battery'];
    final disks = b['disks'];
    if (battery != null && battery is! Map) {
      throw ApiException.unprocessable('battery must be an object', {'battery': 'invalid'});
    }
    if (disks != null && disks is! List) {
      throw ApiException.unprocessable('disks must be a list', {'disks': 'invalid'});
    }
    final rx = _int(b['net_rx_bytes']);
    final tx = _int(b['net_tx_bytes']);
    await db.query('''
      INSERT INTO host_samples(host_id, resolution, ts, cpu_pct, mem_used_bytes, mem_total_bytes,
        load1, load5, load15, temp_c, battery, disks, net_rx_bytes, net_tx_bytes)
      VALUES (@h::uuid, 'raw', @ts, @cpu, @mu, @mt, @l1, @l5, @l15, @t, @bat::jsonb, @dk::jsonb, @rx, @tx)
      ON CONFLICT (host_id, resolution, ts) DO NOTHING
    ''', {
      'h': host!['id'].toString(),
      'ts': now,
      'cpu': _num(b['cpu_pct']),
      'mu': _int(b['mem_used_bytes']),
      'mt': _int(b['mem_total_bytes']),
      'l1': _num(b['load1']),
      'l5': _num(b['load5']),
      'l15': _num(b['load15']),
      't': _num(b['temp_c']),
      'bat': battery == null ? null : jsonEncode(battery),
      'dk': disks == null ? null : jsonEncode(disks),
      'rx': rx,
      'tx': tx,
    });
    // Network totals feed the household's "Internet" usage metrics.
    if (rx != null && tx != null) {
      await db.query('''
        INSERT INTO usage_counters(metric_id, ts, counter)
        SELECT id, @now, @c FROM usage_metrics WHERE source='net_counters'
        ON CONFLICT (metric_id, ts) DO NOTHING
      ''', {'now': now, 'c': rx + tx});
    }
    return jsonOk({'ok': true}, status: 202);
  }

  Map<String, Object?> _sampleJson(Map<String, Object?> r, DateTime now) {
    final bat = _jsonMap(r['battery']);
    final ts = asDateTime(r['ts'])!.toUtc();
    final memUsed = asInt(r['mem_used_bytes']);
    final memTotal = asInt(r['mem_total_bytes']);
    return {
      'ts': ts.toIso8601String(),
      'stale': now.difference(ts) > hostStaleAfter,
      'cpu_pct': asDouble(r['cpu_pct']),
      'mem_used_bytes': memUsed,
      'mem_total_bytes': memTotal,
      'mem_pct': (memUsed != null && memTotal != null && memTotal > 0)
          ? double.parse((memUsed / memTotal * 100).toStringAsFixed(1))
          : null,
      'load1': asDouble(r['load1']),
      'load5': asDouble(r['load5']),
      'load15': asDouble(r['load15']),
      'temp_c': asDouble(r['temp_c']),
      'battery': bat == null ? null : {...bat, 'health_pct': batteryHealthPct(bat)},
      'disks': _jsonList(r['disks']),
    };
  }

  /// GET /server/health[?host_id=] — latest sample plus a 24 h series.
  Future<Response> health(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null);
    final hostId = req.url.queryParameters['host_id'];
    final host = await db.queryOne('''
      SELECT h.id, h.name, h.hostname, h.agent_last_seen_at FROM server_hosts h
      ${hostId == null ? '' : 'WHERE h.id=@id::uuid'}
      ORDER BY h.agent_last_seen_at DESC NULLS LAST LIMIT 1
    ''', hostId == null ? const {} : {'id': hostId});
    if (host == null) return jsonOk({'host': null, 'latest': null, 'series': <Object?>[]});
    final id = host['id'].toString();
    final latest = await db.queryOne('''
      SELECT * FROM host_samples WHERE host_id=@h::uuid AND resolution='raw' ORDER BY ts DESC LIMIT 1
    ''', {'h': id});
    final series = await db.query('''
      SELECT date_bin('15 minutes', ts, TIMESTAMPTZ '2000-01-01') AS b,
             avg(cpu_pct)::float8 AS cpu, avg(temp_c)::float8 AS temp,
             avg(load1)::float8 AS load, avg(mem_used_bytes)::float8 AS mem
      FROM host_samples WHERE host_id=@h::uuid AND resolution='raw' AND ts > now() - interval '24 hours'
      GROUP BY b ORDER BY b
    ''', {'h': id});
    final now = DateTime.now().toUtc();
    return jsonOk({
      'host': {
        'id': id,
        'name': host['name'],
        'hostname': host['hostname'],
        'agent_last_seen_at': asDateTime(host['agent_last_seen_at'])?.toIso8601String(),
      },
      'latest': latest == null ? null : _sampleJson(latest, now),
      'series': [
        for (final s in series)
          {
            'ts': asDateTime(s['b'])!.toUtc().toIso8601String(),
            'cpu_pct': asDouble(s['cpu']),
            'temp_c': asDouble(s['temp']),
            'load1': asDouble(s['load']),
            'mem_used_bytes': asDouble(s['mem'])?.round(),
          }
      ],
    });
  }
}

/// Keeps the sample table small: raw rows older than an hour roll into one
/// hourly row; raw is kept 7 days, hourly 2 years.
Future<void> rollupHostSamples(Db db) async {
  await db.query('''
    INSERT INTO host_samples(host_id, resolution, ts, cpu_pct, mem_used_bytes, mem_total_bytes,
      load1, load5, load15, temp_c, battery, disks, net_rx_bytes, net_tx_bytes)
    SELECT host_id, 'hour', date_trunc('hour', ts), avg(cpu_pct), avg(mem_used_bytes)::bigint,
           max(mem_total_bytes), avg(load1), avg(load5), avg(load15), avg(temp_c),
           (array_agg(battery ORDER BY ts DESC))[1], (array_agg(disks ORDER BY ts DESC))[1],
           max(net_rx_bytes), max(net_tx_bytes)
    FROM host_samples
    WHERE resolution='raw' AND ts < date_trunc('hour', now())
    GROUP BY host_id, date_trunc('hour', ts)
    ON CONFLICT (host_id, resolution, ts) DO NOTHING
  ''');
  await db.query("DELETE FROM host_samples WHERE resolution='raw' AND ts < now() - interval '7 days'");
  await db.query("DELETE FROM host_samples WHERE resolution='hour' AND ts < now() - interval '2 years'");
}
