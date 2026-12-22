import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:homeops_api/src/agent_metrics.dart';
import 'package:homeops_shared/homeops_shared.dart';
import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/helpers.dart';
import 'package:homeops_api/src/media.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/workers.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';

void main() {
  group('host sampling', () {
    test('mount table keeps real drives, once each', () {
      final m = parseMounts('''
proc /proc proc rw 0 0
/dev/mapper/vg-root / ext4 rw 0 0
/dev/loop1 /snap/core/1 squashfs ro 0 0
/dev/sda2 /boot ext4 rw 0 0
/dev/sda1 /boot/efi vfat rw 0 0
/dev/sdb1 /mnt/homeops/disk1 ext4 rw 0 0
/dev/sdb1 /var/lib/docker/volumes/x ext4 rw 0 0
/dev/sdc1 /mnt/My\\040Disk ext4 rw 0 0
homeops /mnt/homeops/pool fuse.mergerfs rw 0 0
''');
      expect(
          m.map((e) => e.mount), ['/', '/mnt/homeops/disk1', '/mnt/My Disk']);
      expect(
          m.map((e) => diskKind(e.mount)), ['system', 'external', 'external']);
    });

    test('network rate and uptime', () {
      expect(byteRate(1000, 11000, const Duration(seconds: 10)), 1000);
      expect(byteRate(5000, 100, const Duration(seconds: 10)), isNull,
          reason: 'counter restarted');
      expect(parseUptime('25891.44 51000.1\n'), 25891);
      expect(parseUptime(''), isNull);
    });
  });

  test('CSV cells cannot start a spreadsheet formula', () {
    expect(csvCell('=HYPERLINK("x")'), '"\'=HYPERLINK(""x"")"');
    expect(csvCell('@sum'), "'@sum");
    expect(csvCell('-1'), "'-1");
    expect(csvCell('Milk, 1L'), '"Milk, 1L"');
    expect(csvCell(null), '');
  });

  test('backup accepts photos and videos but not scriptable images', () {
    for (final ok in [
      'image/jpeg',
      'image/heic',
      'video/mp4',
      'video/quicktime'
    ]) {
      expect(isBackupMime(ok), isTrue, reason: ok);
    }
    for (final bad in [
      'image/svg+xml',
      'text/html',
      'application/pdf',
      'image/jpeg; charset=x'
    ]) {
      expect(isBackupMime(bad), isFalse, reason: bad);
    }
  });

  final dbUrl = Platform.environment['DATABASE_URL'];
  group('utilities (real Postgres + HTTP)',
      skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base, admin, member, hid;
    late Directory media;
    const agentToken = 'agent-test-token-0123456789';

    Future<http.Response> raw(String method, String path,
        {Object? json, String? token}) async {
      final req = http.Request(method, Uri.parse('$base$path'));
      if (token != null) req.headers['authorization'] = 'Bearer $token';
      if (json != null) {
        req.headers['content-type'] = 'application/json';
        req.body = jsonEncode(json);
      }
      return http.Response.fromStream(await req.send());
    }

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {Map<String, Object?>? body, String? token}) async {
      final r = await raw(method, path, json: body, token: token ?? admin);
      return (
        r.statusCode,
        r.body.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(r.body) as Map<String, dynamic>
      );
    }

    String day(DateTime d) => d.toIso8601String().substring(0, 10);

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, notes, stock_movements,
          shopping_items, shopping_lists, grocery_items, bill_occurrences, bills, categories,
          invites, sessions, household_members, users, households, server_hosts CASCADE
      ''');
      media = await Directory.systemTemp.createTemp('homeops-util-');
      final config = Config(
          databaseUrl: dbUrl,
          jwtSecret: 'integration-test-secret-0123456789',
          migrationsDir: 'migrations',
          mediaDir: media.path,
          receiptsDir: '${media.path}/receipts',
          agentToken: agentToken,
          serverLanUrl: 'http://homelab.local:8080');
      final auth = AuthService(db, config);
      await auth.bootstrapIfEmpty(
          email: 'admin@home.test',
          password: 'admin-password-1',
          displayName: 'Admin',
          timezone: 'UTC',
          currency: 'INR');
      server =
          await shelf_io.serve(HomeOpsApp(config, db).call, '127.0.0.1', 0);
      base = 'http://127.0.0.1:${server.port}';
      admin = '';
      final login = await call('POST', '/auth/login',
          body: {'email': 'admin@home.test', 'password': 'admin-password-1'});
      admin = login.$2['access_token'] as String;
      hid = ((login.$2['memberships'] as List).first as Map)['id'] as String;
      final inv = await call('POST', '/invites', body: {
        'household_id': hid,
        'email': 'sam@home.test',
        'role': 'member'
      });
      final acc = await call('POST', '/invites/accept', body: {
        'code': inv.$2['code'],
        'display_name': 'Sam',
        'password': 'password-12345'
      });
      member = acc.$2['access_token'] as String;
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
      await media.delete(recursive: true);
    });

    test('record an earlier payment, see it on the dashboard, undo it',
        () async {
      final bill = await call('POST', '/bills', body: {
        'name': 'Electricity',
        'category': 'electricity',
        'unit': 'kWh',
        'anchor_day': 5,
        'interval_months': 1,
      });
      expect(bill.$1, 201, reason: bill.$2.toString());
      expect(bill.$2['category_id'], isNotNull);
      expect(bill.$2['unit'], 'kWh');
      final id = bill.$2['id'] as String;

      final today = DateTime.now().toUtc();
      final lastYear = DateTime.utc(today.year - 1, today.month, 3);
      final old = await call('POST', '/bills/$id/payments', body: {
        'paid_at': day(lastYear),
        'paid_amount_cents': 123400,
        'units': 210.5
      });
      expect(old.$1, 201, reason: old.$2.toString());
      expect(old.$2['units'], 210.5);

      // A payment dated today settles this month's scheduled entry.
      final now = await call('POST', '/bills/$id/payments',
          body: {
            'paid_at': day(today),
            'paid_amount_cents': 99000,
            'units': 180
          },
          token: member);
      expect(now.$1, 201, reason: now.$2.toString());

      var dash = await call('GET', '/dashboard');
      var row = (dash.$2['bills_overview'] as List).single as Map;
      expect(row['category'], 'Electricity');
      expect(row['last_paid_at'], day(today));
      expect(row['last_paid_cents'], 99000);
      expect(row['last_units'], 180);

      final trends = await call('GET', '/bills/trends?bill_id=$id');
      expect((trends.$2['months'] as List).last['units'], 180);

      // Someone else cannot undo the admin's entry; its payer can.
      expect(
          (await call(
                  'DELETE', '/bills/$id/occurrences/${old.$2['id']}/payment',
                  token: member))
              .$1,
          403);
      expect(
          (await call(
                  'DELETE', '/bills/$id/occurrences/${now.$2['id']}/payment',
                  token: member))
              .$1,
          200);
      dash = await call('GET', '/dashboard');
      row = (dash.$2['bills_overview'] as List).single as Map;
      expect(row['last_paid_cents'], 123400);
      expect(
          (await call(
                  'DELETE', '/bills/$id/occurrences/${old.$2['id']}/payment'))
              .$1,
          200);
      final detail = await call('GET', '/bills/$id');
      expect(
          (detail.$2['history'] as List)
              .where((o) => (o as Map)['paid_at'] != null),
          isEmpty);
    });

    test('due soon is one row per bill, with overdue folded in', () async {
      Future<String> bill(String name) async {
        final r = await call('POST', '/bills', body: {
          'name': name, 'anchor_day': 15, 'interval_months': 1,
          'expected_amount_cents': 10000,
        });
        expect(r.$1, 201, reason: r.$2.toString());
        return r.$2['id'] as String;
      }

      final today = DateTime.now().toUtc();
      final d0 = DateTime.utc(today.year, today.month, today.day);
      DateTime off(int days) => d0.add(Duration(days: days));
      Future<void> occ(String id, int days, {int? paid, String status = 'upcoming'}) =>
          db.query('''
            INSERT INTO bill_occurrences(bill_id, due_date, expected_amount_cents,
                                         paid_amount_cents, paid_at, status)
            VALUES (@b, @d, 10000, @p, @pa, @s)
          ''', {'b': id, 'd': off(days), 'p': paid, 'pa': paid == null ? null : d0, 's': status});

      // Waste: five future months and nothing else, the case in the bug report.
      final waste = await bill('Waste');
      // Water: one overdue, one part-paid overdue, then the future.
      final water = await bill('Water');
      // Gas: overdue and nothing ahead. Due today is not overdue.
      final gas = await bill('Gas');
      final today0 = await bill('Today');
      for (final id in [waste, water, gas, today0]) {
        await db.query('DELETE FROM bill_occurrences WHERE bill_id=@b', {'b': id});
      }
      final before = (await call('GET', '/dashboard')).$2['counts']['overdue_bills'] as int;
      for (final d in [10, 40, 70, 100, 130]) {
        await occ(waste, d);
      }
      await occ(water, -40);
      await occ(water, -10, paid: 3000, status: 'partial');
      for (final d in [20, 50]) {
        await occ(water, d);
      }
      await occ(gas, -5);
      await occ(today0, 0);

      final dash = await call('GET', '/dashboard');
      final due = {
        for (final r in dash.$2['bills_due'] as List) (r as Map)['bill_name']: r
      };
      // Bills, not missed months: Water (two missed) and Gas (one) add two.
      expect((dash.$2['counts']['overdue_bills'] as int) - before, 2);

      // Other tests leave bills behind; only these four are ours.
      expect(due.keys, containsAll(['Waste', 'Water', 'Gas', 'Today']));

      final w = due['Waste'] as Map;
      expect(w['next_due'], day(off(10)));
      expect(w['next_cents'], 10000);
      expect(w['overdue_count'], 0);
      expect(w['overdue_cents'], 0);

      final wa = due['Water'] as Map;
      expect(wa['next_due'], day(off(20)));
      expect(wa['overdue_count'], 2);
      expect(wa['overdue_since'], day(off(-40)));
      expect(wa['overdue_cents'], 10000 + 7000);

      final g = due['Gas'] as Map;
      expect(g['next_due'], isNull);
      expect(g['overdue_cents'], 10000);

      final t = due['Today'] as Map;
      expect(t['next_due'], day(d0));
      expect(t['overdue_count'], 0);

      // Overdue bills come first.
      final names = [
        for (final r in dash.$2['bills_due'] as List) (r as Map)['bill_name']
      ].where(const {'Waste', 'Water', 'Gas', 'Today'}.contains).toList();
      expect(names.take(2).toSet(), {'Water', 'Gas'});
      expect(names.indexOf('Today') < names.indexOf('Waste'), isTrue);
    });

    test('an overpayment rolls onto the next dues, and undoing takes it back', () async {
      final today = DateTime.now().toUtc();
      final d0 = DateTime.utc(today.year, today.month, today.day);
      final a = d0.add(const Duration(days: 5));
      final rec = Recurrence(1, a.day);
      final b = rec.advance(a), c = rec.advance(b);

      Future<(String, Map<String, String>)> setup(String name) async {
        final r = await call('POST', '/bills', body: {
          'name': name, 'anchor_day': a.day, 'interval_months': 1,
          'expected_amount_cents': 10000,
        });
        final id = r.$2['id'] as String;
        await db.query('DELETE FROM bill_occurrences WHERE bill_id=@b', {'b': id});
        final ids = <String, String>{};
        for (final (k, d) in [('a', a), ('b', b), ('c', c)]) {
          final row = await db.queryOne('''
            INSERT INTO bill_occurrences(bill_id, due_date, expected_amount_cents, status)
            VALUES (@b, @d, 10000, 'upcoming') RETURNING id
          ''', {'b': id, 'd': d});
          ids[k] = row!['id'].toString();
        }
        return (id, ids);
      }

      Future<Map<String, Object?>> occ(String id) async =>
          (await db.queryOne('SELECT * FROM bill_occurrences WHERE id=@i::uuid', {'i': id}))!;

      final (id, o) = await setup('Carry');
      final paid = await call('POST', '/bills/$id/occurrences/${o['a']}/pay',
          body: {'paid_amount_cents': 25000, 'paid_at': day(d0), 'carry_forward': true});
      expect(paid.$1, 200, reason: paid.$2.toString());
      expect(paid.$2['paid_amount_cents'], 10000, reason: 'only what was due stays on it');
      expect(paid.$2['carried_forward'], [
        {'due_date': day(b), 'cents': 10000, 'status': 'paid'},
        {'due_date': day(c), 'cents': 5000, 'status': 'partial'},
      ]);
      expect((await occ(o['b']!))['status'], 'paid');
      final cRow = await occ(o['c']!);
      expect((cRow['status'], cRow['paid_amount_cents']), ('partial', 5000));

      // The dashboard warns on the next due that part of it is already paid.
      final dash = await call('GET', '/dashboard');
      final row = (dash.$2['bills_due'] as List).cast<Map>().firstWhere((r) => r['bill_name'] == 'Carry');
      expect(row['next_due'], day(c));
      expect(row['next_cents'], 5000);
      expect(row['next_carried_cents'], 5000);
      // "Last paid" is the real payment, not the credit it left on later dues.
      final overview = (dash.$2['bills_overview'] as List).cast<Map>().firstWhere((r) => r['name'] == 'Carry');
      expect(overview['last_paid_cents'], 10000);

      // Undo: the dues it covered are due again.
      expect((await call('DELETE', '/bills/$id/occurrences/${o['a']}/payment')).$1, 200);
      for (final k in ['a', 'b', 'c']) {
        final r = await occ(o[k]!);
        expect((r['status'], r['paid_amount_cents'], r['paid_at']), ('upcoming', null, null), reason: k);
      }
      expect(await db.query('SELECT 1 FROM occurrence_carries'), isEmpty);

      // Without the box ticked nothing moves: the overpayment stays on the due.
      final (id2, o2) = await setup('No carry');
      final plain = await call('POST', '/bills/$id2/occurrences/${o2['a']}/pay',
          body: {'paid_amount_cents': 25000, 'paid_at': day(d0)});
      expect(plain.$2['paid_amount_cents'], 25000);
      expect(plain.$2['carried_forward'], isEmpty);
      expect((await occ(o2['b']!))['status'], 'upcoming');

      // A bill with no amount cannot say what a later due owes: nothing moves.
      final free = await call('POST', '/bills', body: {'name': 'No amount', 'anchor_day': a.day, 'interval_months': 1});
      final fid = free.$2['id'] as String;
      final first = await db.queryOne(
          'SELECT id FROM bill_occurrences WHERE bill_id=@b ORDER BY due_date LIMIT 1', {'b': fid});
      final open = await call('POST', '/bills/$fid/occurrences/${first!['id']}/pay',
          body: {'paid_amount_cents': 5000, 'paid_at': day(d0), 'carry_forward': true});
      expect(open.$2['carried_forward'], isEmpty);
    });

    test('a bill added late reminds once, in readable money', () async {
      await db.query('DELETE FROM reminders');
      final today = DateTime.now().toUtc();
      final bill = await call('POST', '/bills', body: {
        'name': 'Late bill', 'anchor_day': 1, 'interval_months': 1,
        'expected_amount_cents': 184000, 'reminder_lead_days': [7, 1, 0],
      });
      // Late in the month, both this month's and next month's occurrence have
      // reminder times behind them. A fixed day keeps the test stable.
      final now = DateTime.utc(today.year, today.month, 27, 12);
      await runReminderTick(db, nowOverride: now);
      await runReminderTick(db, nowOverride: now);
      final rows = await db.query(
          "SELECT bill_occurrence_id, title, body FROM reminders "
          "WHERE bill_id=@b AND scheduled_for <= @now",
          {'b': bill.$2['id'], 'now': now});
      expect(rows.length, greaterThan(1));
      expect(rows.map((r) => r['bill_occurrence_id'].toString()).toSet(),
          hasLength(rows.length));
      for (final r in rows) {
        expect(r['body'], contains('expected INR 1840.00'));
        expect(r['body'], isNot(startsWith(' ')));
      }
      await call('DELETE', '/bills/${bill.$2['id']}');
    });

    test('future payments are refused', () async {
      final bill = await call('POST', '/bills',
          body: {'name': 'Water', 'anchor_day': 1, 'interval_months': 1});
      final res = await call('POST', '/bills/${bill.$2['id']}/payments', body: {
        'paid_at': day(DateTime.now().toUtc().add(const Duration(days: 3))),
        'paid_amount_cents': 100,
      });
      expect(res.$1, 422);
    });

    test('a bill photo larger than 2 MB can be attached', () async {
      final bill = await call('POST', '/bills',
          body: {'name': 'Broadband', 'anchor_day': 1, 'interval_months': 1});
      final id = bill.$2['id'] as String;
      final paid = await call('POST', '/bills/$id/payments', body: {
        'paid_at': day(DateTime.now().toUtc()),
        'paid_amount_cents': 500
      });
      final jpeg = Uint8List(5 * 1000 * 1000)
        ..setAll(0, [0xFF, 0xD8, 0xFF, 0xE0]);
      final up = await call(
          'POST', '/bills/$id/occurrences/${paid.$2['id']}/receipts',
          body: {
            'filename': 'bill.jpg',
            'content_type': 'image/jpeg',
            'content_base64': base64Encode(jpeg),
          });
      expect(up.$1, 201, reason: up.$2.toString());
    });

    test('no cross-origin access is offered', () async {
      final r = await raw('GET', '/health');
      expect(r.headers['access-control-allow-origin'], isNull);
      expect(r.headers['x-content-type-options'], 'nosniff');
    });

    test('health reports drives, backup, remote access and power', () async {
      await call('GET', '/usage/metrics'); // creates the default metrics
      final post =
          await raw('POST', '/agent/samples', token: agentToken, json: {
        'hostname': 'box',
        'cpu_pct': 12,
        'uptime_s': 3600,
        'net_rx_bps': 2048,
        'net_tx_bps': 100,
        'disks': [
          {'mount': '/', 'used_bytes': 1, 'total_bytes': 10, 'kind': 'system'},
          {
            'mount': '/mnt/disk1',
            'used_bytes': 2,
            'total_bytes': 20,
            'kind': 'external'
          },
        ],
        'host_status': {
          'power_w': 8.5,
          'energy_wh': 100.0,
          'drives': [
            {'device': '/dev/sda', 'health': 'ok', 'temp_c': 34}
          ],
          'backup': {
            'scheduled': true,
            'result': 'success',
            'last_run': '2026-12-20T02:30:00+00:00'
          },
          'remote': {'state': 'Running', 'online': true},
        },
      });
      expect(post.statusCode, 202, reason: post.body);
      final h = (await call('GET', '/server/health')).$2;
      expect(h['latest']['uptime_s'], 3600);
      expect(h['latest']['net_rx_bps'], 2048);
      expect(h['latest']['power_w'], 8.5);
      expect(h['latest']['power_source'], 'processor');
      expect(h['latest']['disks'], hasLength(2));
      expect(h['drives'], hasLength(1));
      expect(h['backup']['result'], 'success');
      expect(h['remote']['online'], isTrue);
      expect(h['remote']['lan_url'], 'http://homelab.local:8080');

      // Server power is a usage metric fed by the energy total.
      final metrics = (await call('GET', '/usage/metrics')).$2['items'] as List;
      final power =
          metrics.firstWhere((m) => (m as Map)['key'] == 'electricity') as Map;
      expect(power['name'], 'Server power');
      expect(power['configured'], isTrue);
      await db
          .query("UPDATE usage_counters SET ts = ts - interval '2 minutes'");
      await raw('POST', '/agent/samples', token: agentToken, json: {
        'hostname': 'box',
        'host_status': {'energy_wh': 600.0},
      });
      final series = await call('GET', '/usage/metrics/${power['id']}/series');
      expect(series.$2['current']['value'], closeTo(0.5, 0.001));
    });
  });
}
