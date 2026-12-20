import 'package:homeops_api/src/agent_metrics.dart';
import 'package:test/test.dart';

void main() {
  test('cpu percent from two /proc/stat readings', () {
    final a = parseCpuStat('cpu  1000 0 500 8000 500 0 0 0 0 0\ncpu0 1 2 3 4\n');
    final b = parseCpuStat('cpu  1100 0 550 8700 550 0 0 0 0 0\n');
    // total delta = 900, idle delta = 750 → 150 busy of 900
    expect(cpuPercent(a, b), 16.7);
    expect(cpuPercent(a, a), isNull);
    expect(cpuPercent(null, b), isNull);
    expect(parseCpuStat('garbage'), isNull);
  });

  test('meminfo uses MemAvailable', () {
    final m = parseMeminfo('MemTotal:       16384000 kB\nMemFree:  1000 kB\nMemAvailable:   11000000 kB\n')!;
    expect(m.total, 16384000 * 1024);
    expect(m.used, (16384000 - 11000000) * 1024);
    expect(parseMeminfo('nothing'), isNull);
  });

  test('loadavg', () {
    final l = parseLoadavg('0.42 0.51 0.48 1/423 12345\n')!;
    expect([l.l1, l.l5, l.l15], [0.42, 0.51, 0.48]);
    expect(parseLoadavg(''), isNull);
  });

  test('net/dev ignores loopback and container bridges', () {
    const text = '''
Inter-|   Receive                                                |  Transmit
 face |bytes    packets errs drop fifo frame compressed multicast|bytes    packets errs drop fifo colls carrier compressed
    lo: 999 1 0 0 0 0 0 0 999 1 0 0 0 0 0 0
  eth0: 1000 10 0 0 0 0 0 0 500 5 0 0 0 0 0 0
docker0: 777 1 0 0 0 0 0 0 777 1 0 0 0 0 0 0
 wlan0: 200 2 0 0 0 0 0 0 100 1 0 0 0 0 0 0
''';
    final n = parseNetDev(text);
    expect(n.rx, 1200);
    expect(n.tx, 600);
  });

  test('temperature prefers the CPU package zone', () {
    expect(pickTemperature([('acpitz', 90000), ('x86_pkg_temp', 54000)]), 54.0);
    expect(pickTemperature([('acpitz', 41000), ('iwlwifi', 47500)]), 47.5);
    expect(pickTemperature([('x86_pkg_temp', 999999)]), isNull);
    expect(pickTemperature([]), isNull);
  });

  test('battery from energy files (µWh/µW)', () {
    final b = parseBattery({
      'capacity': '80\n', 'status': 'Not charging\n', 'cycle_count': '312\n',
      'energy_full': '41800000\n', 'energy_full_design': '48000000\n', 'power_now': '11200000\n',
    })!;
    expect(b['capacity_pct'], 80);
    expect(b['cycles'], 312);
    expect(b['energy_full_wh'], 41.8);
    expect(b['energy_design_wh'], 48.0);
    expect(b['power_w'], 11.2);
    expect(b['status'], 'Not charging');
  });

  test('battery from charge files needs the voltage', () {
    final b = parseBattery({
      'capacity': '55', 'status': 'Discharging',
      'charge_full': '4000000', 'charge_full_design': '5000000',
      'voltage_now': '12000000', 'current_now': '1000000',
    })!;
    expect(b['energy_full_wh'], 48.0);
    expect(b['energy_design_wh'], 60.0);
    expect(b['power_w'], 12.0);
    expect(parseBattery({}), isNull);
  });

  test('df output keeps real disks and honours the mount filter', () {
    const df = '''
Filesystem     1-blocks        Used   Available Capacity Mounted on
/dev/nvme0n1p2 480000000000 212000000000 268000000000 45% /
tmpfs            8000000000           0   8000000000   0% /dev/shm
/dev/sda1      4000000000000 1800000000000 2200000000000 45% /media drive
overlay        480000000000 212000000000 268000000000 45% /var/lib/docker
''';
    final all = parseDf(df);
    expect(all.map((d) => d['mount']), ['/', '/media drive']);
    expect(parseDf(df, only: {'/'}).single['used_bytes'], 212000000000);
  });

  test('host mount prefix is stripped', () {
    final d = [
      {'mount': '/host/root', 'used_bytes': 1, 'total_bytes': 2},
      {'mount': '/host/root/media', 'used_bytes': 1, 'total_bytes': 2},
      {'mount': '/other', 'used_bytes': 1, 'total_bytes': 2},
    ];
    expect(stripMountPrefix(d, '/host/root').map((e) => e['mount']), ['/', '/media', '/other']);
    expect(stripMountPrefix(d, ''), d);
  });
}
