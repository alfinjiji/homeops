import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'security.dart';
import 'system.dart';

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
  final ProcessStore processes;
  HostHealthHandler(this.db, this.config, this.auth, this.processes);

  /// POST /agent/samples — the host agent pushes one sample every few seconds.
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
    processes.put(b['processes'], now);
    final rx = _int(b['net_rx_bytes']);
    final tx = _int(b['net_tx_bytes']);
    final status = b['host_status'] is Map ? _jsonMap(b['host_status']) : null;
    final bat_ = _jsonMap(battery);
    // Whole-machine draw while on battery; otherwise the processor sensor.
    final discharging = '${bat_?['status']}'.toLowerCase() == 'discharging';
    final batteryW = discharging ? _num(bat_?['power_w']) : null;
    final sensorW = _num(status?['power_w']);
    final extra = <String, Object?>{
      'uptime_s': _int(b['uptime_s']),
      'net_rx_bps': _num(b['net_rx_bps']),
      'net_tx_bps': _num(b['net_tx_bps']),
      'power_w': (batteryW != null && batteryW > 0) ? batteryW : sensorW,
      'power_source': (batteryW != null && batteryW > 0)
          ? 'battery'
          : sensorW != null
              ? 'processor'
              : null,
      'status': status,
    };
    await db.query('''
      INSERT INTO host_samples(host_id, resolution, ts, cpu_pct, mem_used_bytes, mem_total_bytes,
        load1, load5, load15, temp_c, battery, disks, net_rx_bytes, net_tx_bytes, extra)
      VALUES (@h::uuid, 'raw', @ts, @cpu, @mu, @mt, @l1, @l5, @l15, @t, @bat::jsonb, @dk::jsonb, @rx, @tx, @x::jsonb)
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
      'x': jsonEncode(extra),
    });
    // Network totals and processor energy feed the usage metrics. One point a
    // minute is plenty for monthly totals, however often the agent samples.
    Future<void> count(String source, num value) => db.query('''
      INSERT INTO usage_counters(metric_id, ts, counter)
      SELECT m.id, @now, @c FROM usage_metrics m
      WHERE m.source=@s AND NOT EXISTS (
        SELECT 1 FROM usage_counters u WHERE u.metric_id=m.id AND u.ts > @recent)
      ON CONFLICT (metric_id, ts) DO NOTHING
    ''', {'now': now, 'c': value, 's': source, 'recent': now.subtract(const Duration(seconds: 55))});
    if (rx != null && tx != null) await count('net_counters', rx + tx);
    final energy = _num(status?['energy_wh']);
    if (energy != null) await count('server_power', energy);
    return jsonOk({'ok': true}, status: 202);
  }

  Map<String, Object?> _sampleJson(Map<String, Object?> r, DateTime now) {
    final bat = _jsonMap(r['battery']);
    final ts = asDateTime(r['ts'])!.toUtc();
    final memUsed = asInt(r['mem_used_bytes']);
    final memTotal = asInt(r['mem_total_bytes']);
    final extra = _jsonMap(r['extra']) ?? const <String, Object?>{};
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
      'uptime_s': _int(extra['uptime_s']),
      'net_rx_bps': _num(extra['net_rx_bps']),
      'net_tx_bps': _num(extra['net_tx_bps']),
      'power_w': _num(extra['power_w']),
      'power_source': extra['power_source'],
    };
  }

  /// The timer result from the host, plus the newest dump on the storage pool.
  /// Null when neither is known.
  Future<Map<String, Object?>?> _backup(Map<String, Object?>? host) async {
    DateTime? fileAt;
    int? fileBytes;
    var count = 0;
    if (config.storageRoot.isNotEmpty) {
      try {
        final dir = Directory('${config.storageRoot}/pool/db-backups');
        await for (final e in dir.list()) {
          if (e is! File || !e.path.contains('.dump')) continue;
          final stat = await e.stat();
          count++;
          if (fileAt == null || stat.modified.isAfter(fileAt)) {
            fileAt = stat.modified;
            fileBytes = stat.size;
          }
        }
      } on FileSystemException {
        // No backups yet, or the pool is offline.
      }
    }
    if (host == null && fileAt == null) return null;
    return {
      ...?host,
      'file_at': fileAt?.toUtc().toIso8601String(),
      'file_bytes': fileBytes,
      'files': count,
    };
  }

  /// GET /server/health[?host_id=] — latest sample plus a 24 h series.
  Future<Response> health(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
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
             avg(load1)::float8 AS load, avg(mem_used_bytes)::float8 AS mem,
             avg((extra->>'net_rx_bps')::float8 + (extra->>'net_tx_bps')::float8) AS net,
             avg((extra->>'power_w')::float8) AS power
      FROM host_samples WHERE host_id=@h::uuid AND resolution='raw' AND ts > now() - interval '24 hours'
      GROUP BY b ORDER BY b
    ''', {'h': id});
    final now = DateTime.now().toUtc();
    final status = latest == null
        ? null
        : _jsonMap((_jsonMap(latest['extra']) ?? const <String, Object?>{})['status']);
    final devices = await db.queryOne(
        'SELECT count(*) AS n FROM devices WHERE household_id=@h::uuid AND revoked_at IS NULL',
        {'h': hid});
    return jsonOk({
      // What the host status script reports; null until it is installed.
      'drives': _jsonList(status?['drives']),
      'backup': await _backup(_jsonMap(status?['backup'])),
      'remote': {
        ...?_jsonMap(status?['remote']),
        'tailnet_url': config.serverTailnetHost.isEmpty ? null : 'https://${config.serverTailnetHost}',
        'lan_url': config.serverLanUrl.isEmpty ? null : config.serverLanUrl,
        'paired_devices': asInt(devices?['n']) ?? 0,
      },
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
            'net_bps': asDouble(s['net']),
            'power_w': asDouble(s['power']),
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
      load1, load5, load15, temp_c, battery, disks, net_rx_bytes, net_tx_bytes, extra)
    SELECT host_id, 'hour', date_trunc('hour', ts), avg(cpu_pct), avg(mem_used_bytes)::bigint,
           max(mem_total_bytes), avg(load1), avg(load5), avg(load15), avg(temp_c),
           (array_agg(battery ORDER BY ts DESC))[1], (array_agg(disks ORDER BY ts DESC))[1],
           max(net_rx_bytes), max(net_tx_bytes), (array_agg(extra ORDER BY ts DESC))[1]
    FROM host_samples
    WHERE resolution='raw' AND ts < date_trunc('hour', now())
    GROUP BY host_id, date_trunc('hour', ts)
    ON CONFLICT (host_id, resolution, ts) DO NOTHING
  ''');
  // Only the last 24 h of raw samples are ever shown.
  await db.query("DELETE FROM host_samples WHERE resolution='raw' AND ts < now() - interval '2 days'");
  await db.query("DELETE FROM host_samples WHERE resolution='hour' AND ts < now() - interval '2 years'");
  // Thin old counters to one an hour. Totals are differences between points,
  // so they are unchanged.
  await db.query('''
    DELETE FROM usage_counters c WHERE c.ts < now() - interval '2 days' AND EXISTS (
      SELECT 1 FROM usage_counters n WHERE n.metric_id = c.metric_id AND n.ts > c.ts
        AND date_trunc('hour', n.ts) = date_trunc('hour', c.ts))
  ''');
}
