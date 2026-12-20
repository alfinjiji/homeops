import 'dart:convert';

import 'package:homeops_api/src/host_health.dart';
import 'package:homeops_api/src/usage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

DateTime d(int y, int m, int day, [int h = 0]) => DateTime.utc(y, m, day, h);

void main() {
  group('billing cycles', () {
    test('cycle start honours the cycle day, including across a year', () {
      expect(cycleStartFor(d(2026, 12, 20), 1), d(2026, 12, 1));
      expect(cycleStartFor(d(2026, 12, 20), 5), d(2026, 12, 5));
      expect(cycleStartFor(d(2026, 12, 3), 5), d(2026, 11, 5));
      expect(cycleStartFor(d(2027, 1, 3), 5), d(2026, 12, 5));
      expect(cycleStartFor(d(2026, 3, 1), 28), d(2026, 2, 28));
    });

    test('shiftCycle moves whole cycles and wraps years', () {
      expect(shiftCycle(d(2026, 12, 5), 1), d(2027, 1, 5));
      expect(shiftCycle(d(2026, 1, 5), -1), d(2025, 12, 5));
      expect(shiftCycle(d(2026, 12, 1), -11), d(2026, 1, 1));
    });
  });

  group('counter usage', () {
    CounterPoint p(int day, double v) => CounterPoint(d(2026, 12, day), v);

    test('sums consecutive deltas inside the window', () {
      final pts = [p(1, 100), p(5, 130), p(10, 180), p(20, 260)];
      final u = counterUsage(pts, d(2026, 12, 1), d(2026, 12, 31));
      expect(u.total, 160);
      expect(u.hadReset, isFalse);
    });

    test('a counter reset counts usage since reset and never goes negative', () {
      final pts = [p(1, 1000), p(5, 1050), p(6, 20), p(10, 70)];
      final u = counterUsage(pts, d(2026, 12, 1), d(2026, 12, 31));
      // +50, reset (+20), +50
      expect(u.total, 120);
      expect(u.hadReset, isTrue);
    });

    test('an offline gap still attributes the whole delta once', () {
      final pts = [p(1, 0), p(2, 5), p(28, 300)];
      final u = counterUsage(pts, d(2026, 12, 1), d(2026, 12, 31));
      expect(u.total, 300);
    });

    test('points outside the window are ignored', () {
      final pts = [p(1, 0), p(5, 10), p(25, 90)];
      final u = counterUsage(pts, d(2026, 12, 10), d(2026, 12, 31));
      expect(u.total, 80);
    });

    test('empty and single-point series are zero', () {
      expect(counterUsage([], d(2026, 12, 1), d(2026, 12, 31)).total, 0);
      expect(counterUsage([p(3, 5)], d(2026, 12, 1), d(2026, 12, 31)).total, 0);
    });
  });

  group('projection', () {
    test('scales usage so far to the full cycle', () {
      // 20 days of a 31-day cycle.
      expect(projectUsage(100, d(2026, 12, 1), d(2027, 1, 1), d(2026, 12, 21)),
          closeTo(155, 0.01));
    });
    test('does not extrapolate within the first day or after the cycle', () {
      expect(projectUsage(3, d(2026, 12, 1), d(2027, 1, 1), d(2026, 12, 1, 6)), 3);
      expect(projectUsage(100, d(2026, 12, 1), d(2027, 1, 1), d(2027, 1, 2)), 100);
    });
  });

  group('plug adapters', () {
    test('Shelly reads aenergy.total in Wh', () async {
      final client = MockClient((req) async {
        expect(req.url.path, '/rpc/Switch.GetStatus');
        return http.Response(jsonEncode({'aenergy': {'total': 12345.6}}), 200);
      });
      final r = plugReaderFor({'kind': 'shelly', 'url': 'http://10.0.0.5'}, client)!;
      expect(await r.readWh(), 12345.6);
    });

    test('Tasmota reads ENERGY.Total in kWh and converts to Wh', () async {
      final client = MockClient((req) async => http.Response(
          jsonEncode({'StatusSNS': {'ENERGY': {'Total': 12.5}}}), 200));
      final r = plugReaderFor({'kind': 'tasmota', 'url': 'http://10.0.0.6'}, client)!;
      expect(await r.readWh(), 12500);
    });

    test('bad replies and bad config are rejected', () async {
      final bad = MockClient((req) async => http.Response('{}', 200));
      final r = plugReaderFor({'kind': 'shelly', 'url': 'http://10.0.0.5'}, bad)!;
      expect(r.readWh(), throwsA(isA<StateError>()));
      expect(plugReaderFor({'kind': 'shelly', 'url': 'ftp://x'}, bad), isNull);
      expect(plugReaderFor({'kind': 'unknown', 'url': 'http://x'}, bad), isNull);
      expect(plugReaderFor({'kind': 'shelly'}, bad), isNull);
    });
  });

  test('battery health is capacity now over design capacity', () {
    expect(batteryHealthPct({'energy_full_wh': 41.8, 'energy_design_wh': 48.0}), 87.1);
    expect(batteryHealthPct({'energy_full_wh': 50.0, 'energy_design_wh': 48.0}), 100.0);
    expect(batteryHealthPct({'energy_full_wh': 41.8}), isNull);
    expect(batteryHealthPct(null), isNull);
  });
}
