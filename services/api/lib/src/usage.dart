import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';

// ---------------------------------------------------------------------------
// Pure usage math (unit-tested without a database)
// ---------------------------------------------------------------------------

/// Start of the billing cycle that contains [d]. [cycleDay] is 1..28 so every
/// month has it.
DateTime cycleStartFor(DateTime d, int cycleDay) {
  final u = d.toUtc();
  return u.day >= cycleDay
      ? DateTime.utc(u.year, u.month, cycleDay)
      : DateTime.utc(u.year, u.month - 1, cycleDay);
}

/// [start] shifted by [n] whole cycles (negative = earlier).
DateTime shiftCycle(DateTime start, int n) =>
    DateTime.utc(start.year, start.month + n, start.day);

class CounterPoint {
  final DateTime ts;
  final double value;
  const CounterPoint(this.ts, this.value);
}

class CounterUsage {
  final double total;
  final bool hadReset;
  const CounterUsage(this.total, this.hadReset);
}

/// Usage of a cumulative counter between [start] (exclusive) and [end]
/// (inclusive). A decrease means the device reset: the counter restarted from
/// zero, so the new reading itself is the usage since the reset. Usage is
/// never negative.
CounterUsage counterUsage(List<CounterPoint> sorted, DateTime start, DateTime end) {
  var total = 0.0;
  var reset = false;
  for (var i = 1; i < sorted.length; i++) {
    final b = sorted[i];
    if (!b.ts.isAfter(start) || b.ts.isAfter(end)) continue;
    var d = b.value - sorted[i - 1].value;
    if (d < 0) {
      reset = true;
      d = b.value;
    }
    total += d;
  }
  return CounterUsage(total, reset);
}

/// Value projected to the end of the cycle from usage so far. Within the first
/// day there is too little data, so the value is returned unchanged.
double projectUsage(double soFar, DateTime start, DateTime end, DateTime now) {
  final elapsed = now.difference(start).inMinutes / 1440.0;
  final total = end.difference(start).inMinutes / 1440.0;
  if (elapsed < 1 || elapsed >= total) return soFar;
  return soFar * total / elapsed;
}

// ---------------------------------------------------------------------------
// Smart plug adapters (real kWh)
// ---------------------------------------------------------------------------

abstract class PlugReader {
  /// Cumulative energy in watt-hours.
  Future<double> readWh();
}

class ShellyPlugReader implements PlugReader {
  final Uri base;
  final http.Client client;
  ShellyPlugReader(this.base, this.client);

  @override
  Future<double> readWh() async {
    final res = await client
        .get(base.resolve('/rpc/Switch.GetStatus?id=0'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) throw StateError('shelly returned ${res.statusCode}');
    final j = jsonDecode(res.body) as Map;
    final total = (j['aenergy'] as Map?)?['total'];
    if (total is! num) throw StateError('shelly reply has no aenergy.total');
    return total.toDouble();
  }
}

class TasmotaPlugReader implements PlugReader {
  final Uri base;
  final http.Client client;
  TasmotaPlugReader(this.base, this.client);

  @override
  Future<double> readWh() async {
    final res = await client
        .get(base.resolve('/cm?cmnd=Status%208'))
        .timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) throw StateError('tasmota returned ${res.statusCode}');
    final j = jsonDecode(res.body) as Map;
    final total = ((j['StatusSNS'] as Map?)?['ENERGY'] as Map?)?['Total'];
    if (total is! num) throw StateError('tasmota reply has no ENERGY.Total');
    return total.toDouble() * 1000; // Tasmota reports kWh
  }
}

PlugReader? plugReaderFor(Map<String, Object?> config, http.Client client) {
  final url = config['url'];
  final kind = config['kind'];
  if (url is! String || url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
    return null;
  }
  return switch (kind) {
    'shelly' => ShellyPlugReader(uri, client),
    'tasmota' => TasmotaPlugReader(uri, client),
    _ => null,
  };
}

/// Reads every configured plug once and stores the cumulative counter. A
/// plug that is offline simply produces no row (a gap), never a made-up one.
Future<int> pollPlugs(Db db, {http.Client? client, DateTime? now}) async {
  final c = client ?? http.Client();
  final rows = await db.query("SELECT id, config FROM usage_metrics WHERE source='plug'");
  var stored = 0;
  for (final r in rows) {
    final cfg = _asMap(r['config']);
    final reader = plugReaderFor(cfg, c);
    if (reader == null) continue;
    try {
      final wh = await reader.readWh();
      await db.query('''
        INSERT INTO usage_counters(metric_id, ts, counter) VALUES (@m::uuid, @t, @c)
        ON CONFLICT (metric_id, ts) DO NOTHING
      ''', {'m': r['id'].toString(), 't': (now ?? DateTime.now()).toUtc(), 'c': wh});
      stored++;
    } catch (e) {
      stderr.writeln('plug read failed for ${r['id']}: $e');
    }
  }
  return stored;
}

Map<String, Object?> _asMap(Object? v) {
  if (v is Map) return v.map((k, val) => MapEntry(k.toString(), val as Object?));
  if (v is String && v.isNotEmpty) {
    final d = jsonDecode(v);
    if (d is Map) return d.map((k, val) => MapEntry(k.toString(), val as Object?));
  }
  return {};
}

// ---------------------------------------------------------------------------
// Handler
// ---------------------------------------------------------------------------

const _defaultKeys = {'electricity', 'internet', 'storage', 'bills'};

class UsageHandler {
  final Db db;
  final AuthService auth;
  UsageHandler(this.db, this.auth);

  Future<void> _ensureDefaults(String hid) async {
    final cur = (await db.queryOne(
            'SELECT default_currency FROM households WHERE id=@h::uuid', {'h': hid}))?['default_currency']
        ?.toString()
        .trim();
    final defs = [
      ('electricity', 'Server power', 'kWh', 'server_power', 0),
      ('internet', 'Network', 'GB', 'net_counters', 1),
      ('storage', 'Storage', 'GB', 'storage', 2),
      ('bills', 'Bills', cur ?? 'INR', 'bills', 3),
    ];
    for (final d in defs) {
      await db.query('''
        INSERT INTO usage_metrics(household_id, key, name, unit, source, sort)
        VALUES (@h::uuid, @k, @n, @u, @s, @o) ON CONFLICT (household_id, key) DO NOTHING
      ''', {'h': hid, 'k': d.$1, 'n': d.$2, 'u': d.$3, 's': d.$4, 'o': d.$5});
    }
  }

  Map<String, Object?> _metricJson(Map<String, Object?> r) {
    final cfg = _asMap(r['config']);
    final source = r['source'].toString();
    return {
      'id': r['id'].toString(),
      'key': r['key'],
      'name': r['name'],
      'unit': r['unit'],
      'source': source,
      'cycle_day': asInt(r['cycle_day']),
      'history_months': asInt(r['history_months']),
      'alert_threshold': asDouble(r['alert_threshold']),
      'sort': asInt(r['sort']),
      'is_default': _defaultKeys.contains(r['key']),
      // A plug metric has no data until a plug is configured.
      'configured': source != 'plug' || (cfg['url'] is String && (cfg['url'] as String).isNotEmpty),
      'plug_kind': source == 'plug' ? cfg['kind'] : null,
      'plug_url': source == 'plug' ? cfg['url'] : null,
    };
  }

  Future<Map<String, Object?>> _metric(String hid, String id) async {
    final r = await db.queryOne(
        'SELECT * FROM usage_metrics WHERE id=@id::uuid AND household_id=@h::uuid', {'id': id, 'h': hid});
    if (r == null) throw ApiException.notFound('metric not found');
    return r;
  }

  /// Usage in the metric's unit for each period [starts[i], starts[i+1]).
  Future<List<double>> _values(
      String hid, Map<String, Object?> m, List<DateTime> starts, DateTime end, Set<int> resets) async {
    final source = m['source'].toString();
    final out = List<double>.filled(starts.length, 0);
    final bounds = [...starts, end];
    switch (source) {
      case 'plug' || 'net_counters' || 'server_power':
        final rows = await db.query('''
          SELECT ts, counter::float8 AS c FROM usage_counters
          WHERE metric_id=@m::uuid AND ts >= @from ORDER BY ts
        ''', {'m': m['id'].toString(), 'from': starts.first.subtract(const Duration(days: 2))});
        final pts = [for (final r in rows) CounterPoint(asDateTime(r['ts'])!.toUtc(), asDouble(r['c'])!)];
        final div = source == 'net_counters' ? 1e9 : 1000.0; // bytes→GB, Wh→kWh
        for (var i = 0; i < starts.length; i++) {
          final u = counterUsage(pts, bounds[i], bounds[i + 1]);
          out[i] = u.total / div;
          if (u.hadReset) resets.add(i);
        }
      case 'storage':
        for (var i = 0; i < starts.length; i++) {
          final r = await db.queryOne('''
            SELECT (SELECT COALESCE(sum(size_bytes),0) FROM media_items
                     WHERE household_id=@h::uuid AND created_at >= @a AND created_at < @b)
                 + (SELECT COALESCE(sum(rf.size_bytes),0) FROM receipt_files rf
                     JOIN bill_occurrences o ON o.id=rf.bill_occurrence_id
                     JOIN bills bl ON bl.id=o.bill_id
                     WHERE bl.household_id=@h::uuid AND rf.created_at >= @a AND rf.created_at < @b) AS b
          ''', {'h': hid, 'a': bounds[i], 'b': bounds[i + 1]});
          out[i] = asDouble(r!['b'])! / 1e9;
        }
      case 'bills':
        final cat = _asMap(m['config'])['category_id'];
        for (var i = 0; i < starts.length; i++) {
          final r = await db.queryOne('''
            SELECT COALESCE(sum(COALESCE(o.paid_amount_cents, o.expected_amount_cents)),0)::float8 AS c
            FROM bill_occurrences o JOIN bills b ON b.id=o.bill_id
            WHERE b.household_id=@h::uuid AND o.due_date >= @a::date AND o.due_date < @b::date
              ${cat is String ? 'AND b.category_id=@cat::uuid' : ''}
          ''', {'h': hid, 'a': bounds[i], 'b': bounds[i + 1], if (cat is String) 'cat': cat});
          out[i] = asDouble(r!['c'])! / 100.0;
        }
      default: // manual
        final rows = await db.query(
            'SELECT period_start, value::float8 AS v FROM usage_readings WHERE metric_id=@m::uuid',
            {'m': m['id'].toString()});
        for (final r in rows) {
          final ps = asDate(r['period_start'])!;
          for (var i = 0; i < starts.length; i++) {
            if (!ps.isBefore(bounds[i]) && ps.isBefore(bounds[i + 1])) out[i] += asDouble(r['v'])!;
          }
        }
    }
    return out;
  }

  Future<Map<String, Object?>> _series(String hid, Map<String, Object?> m, int months, DateTime now) async {
    final cycleDay = asInt(m['cycle_day'])!;
    final curStart = cycleStartFor(now, cycleDay);
    final starts = [for (var i = months - 1; i >= 0; i--) shiftCycle(curStart, -i)];
    final curEnd = shiftCycle(curStart, 1);
    final resets = <int>{};
    final values = await _values(hid, m, starts, curEnd, resets);
    final cur = values.last;
    final projected = projectUsage(cur, curStart, curEnd, now);
    final prev = months > 1 ? values[values.length - 2] : null;
    final past = values.sublist(0, values.length - 1);
    final avg = past.isEmpty ? null : past.reduce((a, b) => a + b) / past.length;
    final threshold = asDouble(m['alert_threshold']);
    final metric = _metricJson(m);
    if (m['source'] == 'server_power') {
      final any = await db.queryOne(
          'SELECT 1 AS x FROM usage_counters WHERE metric_id=@m::uuid LIMIT 1', {'m': m['id'].toString()});
      metric['configured'] = any != null;
    }
    return {
      'metric': metric,
      'periods': [
        for (var i = 0; i < starts.length; i++)
          {
            'start': isoDate(starts[i]),
            'end': isoDate(i + 1 < starts.length ? starts[i + 1] : curEnd),
            'value': double.parse(values[i].toStringAsFixed(6)),
            'current': i == starts.length - 1,
            'estimated': resets.contains(i),
          }
      ],
      'current': {
        'value': double.parse(cur.toStringAsFixed(6)),
        'projected': double.parse(projected.toStringAsFixed(6)),
        'previous': prev == null ? null : double.parse(prev.toStringAsFixed(6)),
        'delta_pct': (prev == null || prev == 0) ? null : double.parse(((cur / prev - 1) * 100).toStringAsFixed(1)),
        'average': avg == null ? null : double.parse(avg.toStringAsFixed(6)),
        'over_threshold': threshold != null && projected > threshold,
        'elapsed_days': now.difference(curStart).inDays,
        'total_days': curEnd.difference(curStart).inDays,
      },
    };
  }

  /// GET /usage/metrics — every metric with its current-cycle summary.
  Future<Response> list(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    await _ensureDefaults(hid);
    final rows = await db.query(
        'SELECT * FROM usage_metrics WHERE household_id=@h::uuid ORDER BY sort, created_at', {'h': hid});
    final now = DateTime.now().toUtc();
    final items = <Map<String, Object?>>[];
    for (final r in rows) {
      final s = await _series(hid, r, 2, now);
      items.add({...(s['metric'] as Map<String, Object?>), 'current': s['current']});
    }
    return jsonOk({'items': items});
  }

  /// GET /usage/metrics/{id}/series?months=6|12
  Future<Response> series(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null);
    final m = await _metric(hid, id);
    final q = int.tryParse(req.url.queryParameters['months'] ?? '');
    final months = (q ?? asInt(m['history_months'])!).clamp(2, 24);
    return jsonOk(await _series(hid, m, months, DateTime.now().toUtc()));
  }

  String _slug(String name) {
    final s = name.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]+'), '-').replaceAll(RegExp(r'^-+|-+$'), '');
    return s.isEmpty ? 'metric' : s;
  }

  Map<String, Object?> _plugConfig(Map<String, Object?> b) {
    final kind = b['plug_kind'];
    final url = b['plug_url'];
    if (kind != 'shelly' && kind != 'tasmota') {
      throw ApiException.unprocessable('plug_kind must be shelly or tasmota', {'plug_kind': 'invalid'});
    }
    final uri = url is String ? Uri.tryParse(url) : null;
    if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) {
      throw ApiException.unprocessable('plug_url must be an http(s) address', {'plug_url': 'invalid'});
    }
    return {'kind': kind, 'url': url};
  }

  /// POST /usage/metrics (admin) — a custom metric: manual readings, or a
  /// smart plug.
  Future<Response> create(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final b = await readJsonBody(req);
    final name = reqString(b, 'name');
    final unit = reqString(b, 'unit');
    if (name.length > 40 || unit.length > 12) {
      throw ApiException.unprocessable('name or unit is too long');
    }
    final source = optString(b, 'source') ?? 'manual';
    if (source != 'manual' && source != 'plug') {
      throw ApiException.unprocessable('source must be manual or plug', {'source': 'invalid'});
    }
    final cfg = source == 'plug' ? _plugConfig(b) : <String, Object?>{};
    var key = _slug(name);
    final taken = await db.queryOne(
        'SELECT 1 AS x FROM usage_metrics WHERE household_id=@h::uuid AND key=@k', {'h': hid, 'k': key});
    if (taken != null) key = '$key-${DateTime.now().millisecondsSinceEpoch % 100000}';
    final row = await db.queryOne('''
      INSERT INTO usage_metrics(household_id, key, name, unit, source, config, sort)
      VALUES (@h::uuid, @k, @n, @u, @s, @c::jsonb,
              COALESCE((SELECT max(sort)+1 FROM usage_metrics WHERE household_id=@h::uuid), 0))
      RETURNING *
    ''', {'h': hid, 'k': key, 'n': name, 'u': unit, 's': source, 'c': jsonEncode(cfg)});
    await audit(db, hid, user.id, 'usage_metric', row!['id'].toString(), 'create');
    return jsonOk(_metricJson(row), status: 201);
  }

  /// PATCH /usage/metrics/{id} (admin) — the customization controls.
  Future<Response> patch(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final m = await _metric(hid, id);
    final b = await readJsonBody(req);
    final sets = <String>[];
    final p = <String, Object?>{'id': id};
    if (b.containsKey('name')) {
      sets.add('name=@name');
      p['name'] = reqString(b, 'name');
    }
    if (b.containsKey('cycle_day')) {
      final v = b['cycle_day'];
      if (v is! int || v < 1 || v > 28) {
        throw ApiException.unprocessable('cycle_day must be 1-28', {'cycle_day': 'invalid'});
      }
      sets.add('cycle_day=@cd');
      p['cd'] = v;
    }
    if (b.containsKey('history_months')) {
      final v = b['history_months'];
      if (v != 6 && v != 12) {
        throw ApiException.unprocessable('history_months must be 6 or 12', {'history_months': 'invalid'});
      }
      sets.add('history_months=@hm');
      p['hm'] = v;
    }
    if (b.containsKey('alert_threshold')) {
      final v = b['alert_threshold'];
      if (v != null && (v is! num || v < 0)) {
        throw ApiException.unprocessable('alert_threshold must be a positive number or null', {'alert_threshold': 'invalid'});
      }
      sets.add('alert_threshold=@at');
      p['at'] = v;
    }
    if (b.containsKey('plug_kind') || b.containsKey('plug_url')) {
      if (m['source'] != 'plug' && m['source'] != 'server_power') {
        throw ApiException.unprocessable('only power metrics have a plug', {'plug_url': 'invalid'});
      }
      // A plug replaces the processor sensor, whose readings count differently.
      if (m['source'] == 'server_power') {
        sets.add("source='plug'");
        await db.query('DELETE FROM usage_counters WHERE metric_id=@m::uuid', {'m': id});
      }
      sets.add('config=@cfg::jsonb');
      p['cfg'] = jsonEncode(_plugConfig(b));
    }
    if (sets.isEmpty) throw ApiException.badRequest('nothing to update');
    final row = await db.queryOne(
        'UPDATE usage_metrics SET ${sets.join(', ')} WHERE id=@id::uuid RETURNING *', p);
    await audit(db, hid, user.id, 'usage_metric', id, 'update');
    return jsonOk(_metricJson(row!));
  }

  /// DELETE /usage/metrics/{id} (admin) — custom metrics only.
  Future<Response> delete(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    final m = await _metric(hid, id);
    if (_defaultKeys.contains(m['key'])) {
      throw ApiException.unprocessable('built-in metrics cannot be deleted');
    }
    await db.query('DELETE FROM usage_metrics WHERE id=@id::uuid', {'id': id});
    await audit(db, hid, user.id, 'usage_metric', id, 'delete');
    return jsonOk({'ok': true});
  }

  /// POST /usage/metrics/{id}/readings — a manual reading for the cycle that
  /// contains `date`. Replaces an earlier reading for the same cycle.
  Future<Response> addReading(Request req, AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null);
    final m = await _metric(hid, id);
    if (m['source'] != 'manual') {
      throw ApiException.unprocessable('only manual metrics take readings');
    }
    final b = await readJsonBody(req);
    final date = parseBodyDate(b['date'], 'date');
    final v = b['value'];
    if (v is! num || v < 0) {
      throw ApiException.unprocessable('value must be a non-negative number', {'value': 'invalid'});
    }
    final start = cycleStartFor(date, asInt(m['cycle_day'])!);
    await db.query('''
      INSERT INTO usage_readings(metric_id, period_start, value) VALUES (@m::uuid, @s::date, @v)
      ON CONFLICT (metric_id, period_start) DO UPDATE SET value = EXCLUDED.value
    ''', {'m': id, 's': start, 'v': v});
    return jsonOk({'period_start': isoDate(start), 'value': v}, status: 201);
  }
}
