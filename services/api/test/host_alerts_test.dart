import 'dart:convert';
import 'dart:io';

import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/host_alerts.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:test/test.dart';

void main() {
  final now = DateTime.utc(2026, 12, 22, 12);

  group('evaluate', () {
    Set<String> keys(HostReadings r, [Set<String> active = const {}]) =>
        {for (final f in evaluate(r, active, now)) f.key};

    test('drive thresholds with a margin', () {
      expect(keys(const HostReadings(diskPct: 79.9)), isEmpty);
      expect(keys(const HostReadings(diskPct: 80)), {'disk_warn'});
      expect(keys(const HostReadings(diskPct: 91)), {'disk_crit'});
      // Hovering just under a line does not close it ...
      expect(keys(const HostReadings(diskPct: 78.5), {'disk_warn'}), {'disk_warn'});
      // ... until it is clearly below.
      expect(keys(const HostReadings(diskPct: 77), {'disk_warn'}), isEmpty);
      expect(keys(const HostReadings(diskPct: 88.5), {'disk_crit'}), {'disk_crit', 'disk_warn'});
    });

    test('remote access is raised after five minutes offline, and clears when back', () {
      DateTime ago(int m) => now.subtract(Duration(minutes: m));
      expect(keys(HostReadings(tailnetDownSince: ago(2))), isEmpty);
      expect(keys(HostReadings(tailnetDownSince: ago(5))), {'tailscale'});
      expect(keys(HostReadings(tailnetDownSince: ago(90))), {'tailscale'});
      // Up again, or never set up (no sidecar): nothing to report.
      expect(keys(const HostReadings(), {'tailscale'}), isEmpty);
      // It was already down when monitoring began: recorded, not announced.
      expect(evaluate(HostReadings(tailnetDownSince: ago(90)), const {}, now).single.baseline, isTrue);
    });

    test('failed units, drives and the backup', () {
      final r = HostReadings(
        failedUnits: const ['web.service'],
        driveHealth: const {'sda': 'ok', 'sdb': 'failing'},
        backup: {'result': 'exit-code', 'last_run': now.toIso8601String()},
      );
      expect(keys(r), {'unit:web.service', 'drive:sdb', 'backup'});
      expect(keys(HostReadings(backup: {'result': 'success', 'last_run': now.toIso8601String()})), isEmpty);
      final old = now.subtract(const Duration(hours: 37)).toIso8601String();
      expect(keys(HostReadings(backup: {'result': 'success', 'last_run': old})), {'backup'});
      expect(keys(const HostReadings(backup: {'result': null, 'last_run': null})), isEmpty);
    });

    test('temperature and memory must hold for five minutes', () {
      expect(keys(const HostReadings(tempPeakC: 95)), isEmpty); // a spike
      expect(keys(const HostReadings(tempFloorC: 86, tempPeakC: 90)), {'temp'});
      expect(keys(const HostReadings(tempFloorC: 80, tempPeakC: 90), {'temp'}), {'temp'});
      expect(keys(const HostReadings(tempFloorC: 70, tempPeakC: 81), {'temp'}), isEmpty);
      expect(keys(const HostReadings(memoryFloorPct: 93, memoryPeakPct: 95)), {'memory'});
    });

    test('alert text never carries log lines', () {
      final f = evaluate(const HostReadings(failedUnits: ['web.service']), {}, now).single;
      expect('${f.title} ${f.body}', 'web.service failed See Server → Tasks in the app.');
    });
  });

  final dbUrl = Platform.environment['DATABASE_URL'];
  group('alerts (real Postgres)', skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late Directory state;
    late Config config;
    late String hostId;
    var clock = DateTime.utc(2026, 12, 22, 12);

    void services(List<String> failed) => File('${state.path}/system.json').writeAsStringSync(jsonEncode({
          'schema': 1,
          'services': [
            for (final n in failed) {'name': n, 'state': 'failed'},
            {'name': 'ok.service', 'state': 'active'},
          ],
        }));

    Future<void> sample(DateTime at,
        {double? used, double? temp, int mem = 50, Object? status}) async {
      await db.query('''
        INSERT INTO host_samples(host_id, resolution, ts, temp_c, mem_used_bytes, mem_total_bytes, disks, extra)
        VALUES (@h::uuid,'raw',@ts,@t,@m,100,@d::jsonb,@x::jsonb)
      ''', {
        'h': hostId,
        'ts': at,
        't': temp,
        'm': mem,
        'd': jsonEncode([
          {'mount': '/', 'used_bytes': used ?? 10, 'total_bytes': 100}
        ]),
        'x': jsonEncode({'status': status}),
      });
    }

    Future<int> tick([Duration step = const Duration(minutes: 1)]) async {
      clock = clock.add(step);
      return runServerAlerts(db, config, nowOverride: clock);
    }

    Future<List<Map<String, Object?>>> reminders() => db.query(
        "SELECT title, status FROM reminders WHERE kind='server' AND dedupe_key LIKE 'hostalert:%' ORDER BY title");

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      state = await Directory.systemTemp.createTemp('homeops-alerts-');
      config = Config(
          databaseUrl: dbUrl,
          jwtSecret: 'integration-test-secret-0123456789',
          migrationsDir: 'migrations',
          hostStateDir: state.path,
          dockerHostName: 'alert-host');
    });

    setUp(() async {
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, invites, sessions, host_jobs,
          host_alerts, household_members, users, households, server_hosts CASCADE
      ''');
      await AuthService(db, config).bootstrapIfEmpty(
          email: 'admin@home.test', password: 'admin-password-1', displayName: 'Admin',
          timezone: 'UTC', currency: 'INR');
      hostId = (await db.queryOne(
              "INSERT INTO server_hosts(name, hostname) VALUES ('Home','alert-host') RETURNING id"))!['id']
          .toString();
      clock = DateTime.utc(2026, 12, 22, 12);
      for (final f in state.listSync()) {
        f.deleteSync();
      }
    });

    tearDownAll(() async {
      await db.close();
      await state.delete(recursive: true);
    });

    test('units already failed at the first run stay quiet; a new one speaks once', () async {
      services(['old.service']);
      expect(await tick(), 0);
      expect(await tick(), 0);
      services(['old.service', 'new.service']);
      expect(await tick(), 1);
      expect(await tick(), 0); // not again while it stays failed
      expect((await reminders()).map((r) => r['title']), ['new.service failed']);
    });

    test('recovery completes the reminder; a later failure opens a new one', () async {
      services([]);
      await tick();
      services(['web.service']);
      await tick();
      services([]);
      await tick();
      expect((await reminders()).single['status'], 'done');
      services(['web.service']);
      expect(await tick(), 1);
      expect((await reminders()).map((r) => r['status']), ['done', 'pending']);
    });

    test('marking it done does not bring it back while the problem lasts', () async {
      services([]);
      await tick();
      services(['web.service']);
      await tick();
      await db.query("UPDATE reminders SET status='done' WHERE kind='server'");
      expect(await tick(), 0);
      expect(await tick(), 0);
      expect((await reminders()).single['status'], 'done');
    });

    test('a nearly full drive alerts at 80 and 90 percent, and closes below the margin', () async {
      await sample(clock, used: 82);
      expect(await tick(const Duration(seconds: 1)), 1);
      await sample(clock.add(const Duration(seconds: 5)), used: 91);
      expect(await tick(const Duration(seconds: 10)), 1);
      expect((await reminders()).map((r) => r['title']), ['System drive is 82% full', 'System drive is 91% full']);
      await sample(clock.add(const Duration(seconds: 5)), used: 70);
      await tick(const Duration(seconds: 10));
      expect((await reminders()).map((r) => r['status']), ['done', 'done']);
    });

    test('heat counts only when it lasts five minutes', () async {
      for (var i = 0; i < 31; i++) {
        await sample(clock.subtract(Duration(seconds: 300 - i * 10)), temp: i == 3 ? 60 : 90);
      }
      expect(await tick(const Duration(seconds: 1)), 0); // one cool reading in the window
      await db.query('TRUNCATE host_samples');
      for (var i = 0; i < 31; i++) {
        await sample(clock.subtract(Duration(seconds: 290 - i * 10)), temp: 90);
      }
      expect(await tick(const Duration(seconds: 1)), 1);
      expect((await reminders()).single['title'], 'The server is running hot');
    });

    test('a failed backup and a failing drive come from the host status', () async {
      services([]);
      await sample(clock, status: {
        'backup': {'result': 'exit-code', 'last_run': clock.toIso8601String()},
        'drives': [
          {'device': '/dev/sdb', 'health': 'failing'}
        ],
      });
      // The failing drive was there from the start: only the backup speaks.
      expect(await tick(const Duration(seconds: 1)), 1);
      expect((await reminders()).single['title'], 'The nightly backup failed');
    });

    test('nothing happens without a host or a household', () async {
      await db.query('TRUNCATE server_hosts CASCADE');
      expect(await tick(), 0);
    });
  });
}
