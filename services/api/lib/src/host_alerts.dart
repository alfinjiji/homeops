import 'config.dart';
import 'db.dart';
import 'helpers.dart';
import 'system.dart';

/// Thresholds for server alerts. The drive and the two sustained readings
/// clear a little below where they fire, so a value hovering at the line does
/// not raise the alert again and again.
const diskWarnPct = 80.0, diskCritPct = 90.0, diskMargin = 2.0;
const tempLimitC = 85.0, memoryLimitPct = 92.0, sustainedMargin = 3.0;
const sustainedFor = Duration(minutes: 5);
const backupOverdue = Duration(hours: 36);
const tailnetDownFor = Duration(minutes: 5);

/// One problem found on the server right now.
class Finding {
  /// Stable per problem: `disk_warn`, `unit:nginx.service`, …
  final String key;
  final String title;
  final String body;

  /// Already there when monitoring began: recorded without a reminder.
  final bool baseline;
  const Finding(this.key, this.title, this.body, {this.baseline = false});
}

/// What the evaluation looks at, gathered from the database and the reports.
class HostReadings {
  final double? diskPct;
  final List<String> failedUnits;
  final Map<String, Object?>? backup;
  final Map<String, String> driveHealth; // device → ok, warning, failing
  /// When the server's Tailscale node went offline; null while it is up, when
  /// it is not set up, or when the report is too old to trust.
  final DateTime? tailnetDownSince;
  /// Lowest temperature and memory use over the last [sustainedFor], when
  /// samples cover all of it.
  final double? tempFloorC, memoryFloorPct;
  final double? tempPeakC, memoryPeakPct;
  const HostReadings({
    this.diskPct,
    this.failedUnits = const [],
    this.backup,
    this.driveHealth = const {},
    this.tailnetDownSince,
    this.tempFloorC,
    this.tempPeakC,
    this.memoryFloorPct,
    this.memoryPeakPct,
  });
}

/// The problems present now. [active] holds the keys that are already open,
/// so they stay open until the value is clearly back to normal.
List<Finding> evaluate(HostReadings r, Set<String> active, DateTime now) {
  final out = <Finding>[];
  final pct = r.diskPct;
  if (pct != null) {
    bool over(String key, double limit) =>
        pct >= limit || (active.contains(key) && pct >= limit - diskMargin);
    String shown() => '${pct.round()}%';
    if (over('disk_crit', diskCritPct)) {
      out.add(Finding('disk_crit', 'System drive is ${shown()} full',
          'Free up space in the app under Server → System.'));
    }
    // Past 90% the drive alert is the critical one; 80% returns when it drops.
    if (over('disk_warn', diskWarnPct) && (pct < diskCritPct || active.contains('disk_warn'))) {
      out.add(Finding('disk_warn', 'System drive is ${shown()} full',
          'Free up space in the app under Server → System.'));
    }
  }
  for (final unit in r.failedUnits) {
    out.add(Finding('unit:$unit', '$unit failed', 'See Server → Tasks in the app.',
        baseline: true));
  }
  final backup = r.backup;
  if (backup != null) {
    final result = backup['result'];
    final last = asDateTime(backup['last_run']);
    if (result is String && result != 'success') {
      out.add(const Finding('backup', 'The nightly backup failed', 'Check Server → Health.'));
    } else if (last != null && now.difference(last) > backupOverdue) {
      out.add(const Finding('backup', 'The nightly backup is overdue', 'Check Server → Health.'));
    }
  }
  r.driveHealth.forEach((device, health) {
    if (health == 'warning' || health == 'failing') {
      out.add(Finding('drive:$device', 'Drive $device health: $health',
          'Back up your data. See Server → Health.',
          baseline: true));
    }
  });
  final down = r.tailnetDownSince;
  if (down != null && now.difference(down) >= tailnetDownFor) {
    out.add(const Finding('tailscale', 'Remote access is offline',
        'The server is not reachable away from home. See Server → Network.',
        baseline: true));
  }
  bool held(String key, double? floor, double? peak, double limit) =>
      (floor != null && floor >= limit) ||
      (active.contains(key) && peak != null && peak >= limit - sustainedMargin);
  if (held('temp', r.tempFloorC, r.tempPeakC, tempLimitC)) {
    out.add(const Finding('temp', 'The server is running hot',
        'Above 85 °C for 5 minutes. Check the airflow and the fan.'));
  }
  if (held('memory', r.memoryFloorPct, r.memoryPeakPct, memoryLimitPct)) {
    out.add(const Finding('memory', 'The server is almost out of memory',
        'Above 92% for 5 minutes. See Server → Tasks for what uses it.'));
  }
  return out;
}

/// One pass, run from the one-minute tick: reads the server's state, opens a
/// reminder for each new problem and closes it when the problem is gone.
/// Returns the number of reminders opened.
Future<int> runServerAlerts(Db db, Config config, {DateTime? nowOverride}) async {
  final now = (nowOverride ?? DateTime.now()).toUtc();
  final household = await db.queryOne('SELECT id FROM households ORDER BY created_at LIMIT 1');
  final host = await db.queryOne('''
    SELECT id, name FROM server_hosts
    ORDER BY (hostname = @h) DESC, agent_last_seen_at DESC NULLS LAST LIMIT 1
  ''', {'h': config.dockerHostName});
  if (household == null || host == null) return 0;
  final hostId = host['id'].toString();

  final active = {
    for (final r in await db.query(
        'SELECT key FROM host_alerts WHERE host_id=@h::uuid AND cleared_at IS NULL',
        {'h': hostId}))
      r['key'] as String
  };
  final report = readReport(config.hostStateDir, 'system.json');
  final scan = readReport(config.hostStateDir, 'scan.json');
  final findings = evaluate(await _readings(db, hostId, config.hostStateDir, report, scan, now), active, now);
  return _apply(db, household['id'].toString(), hostId, host['name'].toString(), findings,
      active, now);
}

Future<HostReadings> _readings(Db db, String hostId, String hostDir,
    Map<String, Object?>? report, Map<String, Object?>? scan, DateTime now) async {
  final latest = await db.queryOne('''
    SELECT ts, disks, extra FROM host_samples
    WHERE host_id=@h::uuid AND resolution='raw' ORDER BY ts DESC LIMIT 1
  ''', {'h': hostId});
  final fresh = latest != null && now.difference(asDateTime(latest['ts'])!) < const Duration(minutes: 5);

  double? diskPct;
  if (fresh) {
    final disks = latest['disks'];
    for (final d in disks is List ? disks : const []) {
      if (d is Map && d['mount'] == '/' && asInt(d['total_bytes']) != null && asInt(d['total_bytes'])! > 0) {
        diskPct = asInt(d['used_bytes'])! * 100 / asInt(d['total_bytes'])!;
      }
    }
  }
  if (diskPct == null && scan?['drive'] is Map) {
    final drive = (scan!['drive'] as Map);
    final total = asInt(drive['total_bytes']) ?? 0;
    if (total > 0) diskPct = (asInt(drive['used_bytes']) ?? 0) * 100 / total;
  }

  final status = fresh && latest['extra'] is Map ? (latest['extra'] as Map)['status'] : null;
  final drives = <String, String>{};
  for (final d in status is Map && status['drives'] is List ? status['drives'] as List : const []) {
    if (d is Map && d['device'] is String && d['health'] is String) {
      drives[d['device'] as String] = d['health'] as String;
    }
  }

  // Every sample in the last five minutes, and the minutes must be covered.
  final window = await db.queryOne('''
    SELECT count(*) AS n, min(ts) AS first,
           min(temp_c) AS tmin, max(temp_c) AS tmax,
           min(mem_used_bytes * 100.0 / NULLIF(mem_total_bytes, 0)) AS mmin,
           max(mem_used_bytes * 100.0 / NULLIF(mem_total_bytes, 0)) AS mmax
    FROM host_samples
    WHERE host_id=@h::uuid AND resolution='raw' AND ts > @since
  ''', {'h': hostId, 'since': now.subtract(sustainedFor)});
  final first = asDateTime(window?['first']);
  final covered = (asInt(window?['n']) ?? 0) >= 12 &&
      first != null &&
      now.difference(first) >= sustainedFor - const Duration(seconds: 45);

  // Trusted only while the host script is still writing it.
  final tailnet = readReport(hostDir, 'tailnet.json');
  final tailnetAt = asDateTime(tailnet?['updated_at']);
  final tailnetDown = tailnetAt != null && now.difference(tailnetAt) < const Duration(minutes: 5)
      ? asDateTime(tailnet?['offline_since'])
      : null;

  return HostReadings(
    diskPct: diskPct,
    tailnetDownSince: tailnetDown,
    failedUnits: [
      if (report != null && report['services'] is List)
        for (final s in report['services'] as List)
          if (s is Map && s['state'] == 'failed' && s['name'] is String) s['name'] as String
    ],
    backup: status is Map && status['backup'] is Map
        ? (status['backup'] as Map).cast<String, Object?>()
        : null,
    driveHealth: drives,
    tempFloorC: covered ? asDouble(window!['tmin']) : null,
    tempPeakC: asDouble(window?['tmax']),
    memoryFloorPct: covered ? asDouble(window!['mmin']) : null,
    memoryPeakPct: asDouble(window?['mmax']),
  );
}

Future<int> _apply(Db db, String householdId, String hostId, String hostName,
    List<Finding> findings, Set<String> active, DateTime now) async {
  final seen = await db.queryOne(
      "SELECT 1 AS x FROM host_alerts WHERE host_id=@h::uuid AND key='_baseline'",
      {'h': hostId});
  final first = seen == null;
  if (first) {
    await db.query("INSERT INTO host_alerts(host_id, key, since) VALUES (@h::uuid, '_baseline', @now)",
        {'h': hostId, 'now': now});
  }
  var opened = 0;
  final present = {for (final f in findings) f.key};
  for (final f in findings) {
    if (active.contains(f.key)) continue;
    final row = await db.queryOne('''
      INSERT INTO host_alerts(host_id, key, since) VALUES (@h::uuid, @k, @now)
      ON CONFLICT (host_id, key) DO UPDATE SET since=@now, cleared_at=NULL
      RETURNING since
    ''', {'h': hostId, 'k': f.key, 'now': now});
    if (f.baseline && first) continue; // there before we began: stay quiet
    final created = await db.query('''
      INSERT INTO reminders(household_id, kind, title, body, scheduled_for, dedupe_key)
      VALUES (@hh::uuid,'server',@t,@b,@now,@dk)
      ON CONFLICT (dedupe_key) DO NOTHING RETURNING id
    ''', {
      'hh': householdId,
      't': f.title,
      'b': '$hostName · ${f.body}',
      'now': now,
      'dk': _dedupe(hostId, f.key, asDateTime(row!['since'])!),
    });
    if (created.isNotEmpty) opened++;
  }
  for (final key in active) {
    if (key == '_baseline' || present.contains(key)) continue;
    final closed = await db.queryOne('''
      UPDATE host_alerts SET cleared_at=@now WHERE host_id=@h::uuid AND key=@k
      RETURNING since
    ''', {'h': hostId, 'k': key, 'now': now});
    await db.query('''
      UPDATE reminders SET status='done', completed_at=@now
      WHERE dedupe_key=@dk AND status <> 'done'
    ''', {'now': now, 'dk': _dedupe(hostId, key, asDateTime(closed!['since'])!)});
  }
  return opened;
}

String _dedupe(String hostId, String key, DateTime since) =>
    'hostalert:$hostId:$key:${since.toUtc().millisecondsSinceEpoch}';
