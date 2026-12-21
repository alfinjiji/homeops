import 'package:homeops_api/src/agent_metrics.dart';
import 'package:test/test.dart';

String stat(int pid, String name, {int utime = 0, int stime = 0, int start = 100}) =>
    '$pid ($name) S 1 1 1 0 -1 4194304 0 0 0 0 $utime $stime 0 0 20 0 1 0 $start 1000 10 0';

String status({int uid = 0, int? rssKb = 100}) =>
    'Name:\tx\nUid:\t$uid\t$uid\t$uid\t$uid\n${rssKb == null ? '' : 'VmRSS:\t  $rssKb kB\n'}';

void main() {
  test('names with spaces and parentheses', () {
    final p = parseProcess(7, stat(7, 'a (b) c)', utime: 3, stime: 4), status(uid: 33))!;
    expect((p.name, p.ticks, p.uid, p.rssBytes), ('a (b) c)', 7, 33, 102400));
  });

  test('kernel threads and vanished processes are skipped', () {
    expect(parseProcess(2, stat(2, 'kthreadd'), status(rssKb: null)), isNull);
    expect(parseProcess(3, '', ''), isNull);
    expect(parseProcess(3, '3 (gone', status()), isNull);
  });

  test('CPU comes from the change between two readings', () {
    final before = ProcStat(1, 'busy', 100, 5, 0, 10);
    final reused = ProcStat(2, 'old', 900, 5, 0, 10);
    final top = topProcesses(
      [const ProcStat(1, 'busy', 150, 5, 0, 10), const ProcStat(2, 'new', 950, 9, 1000, 10)],
      {1: before, 2: reused},
      200,
      parsePasswd('root:x:0:0:root:/root:/bin/sh\n'),
    );
    final byName = {for (final p in top) p['name']: p};
    expect(byName['busy']!['cpu_pct'], 25.0);
    expect(byName['busy']!['user'], 'root');
    expect(byName['new']!['cpu_pct'], 0.0); // a different process on the same pid
    expect(byName['new']!['user'], '1000');
  });

  test('keeps the top of both CPU and memory, up to the limit', () {
    final now = [for (var i = 1; i <= 100; i++) ProcStat(i, 'p$i', i == 1 ? 90 : 0, 1, 0, i * 10)];
    final before = {for (final p in now) p.pid: ProcStat(p.pid, p.name, 0, 1, 0, 0)};
    final top = topProcesses(now, before, 100, const {}, limit: 10);
    expect(top, hasLength(10));
    final names = top.map((p) => p['name']).toSet();
    expect(names, containsAll(['p1', 'p100', 'p99']));
  });
}
