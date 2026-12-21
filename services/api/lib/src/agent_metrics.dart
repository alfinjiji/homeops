/// Pure parsers for the host agent: they turn the text of /proc and /sys files
/// into the sample the API stores. Kept free of file access so they can be
/// unit-tested with fixtures.
library;

class CpuTimes {
  final int idle;
  final int total;
  const CpuTimes(this.idle, this.total);
}

/// Aggregate "cpu " line of /proc/stat.
CpuTimes? parseCpuStat(String stat) {
  for (final line in stat.split('\n')) {
    if (!line.startsWith('cpu ')) continue;
    final f = line.split(RegExp(r'\s+')).skip(1).map(int.tryParse).toList();
    if (f.length < 4 || f.any((v) => v == null)) return null;
    final v = f.cast<int>();
    final idle = v[3] + (v.length > 4 ? v[4] : 0); // idle + iowait
    // guest time is already counted inside user/nice
    final total = v.take(8).reduce((a, b) => a + b);
    return CpuTimes(idle, total);
  }
  return null;
}

double? cpuPercent(CpuTimes? prev, CpuTimes? cur) {
  if (prev == null || cur == null) return null;
  final dt = cur.total - prev.total;
  if (dt <= 0) return null;
  final busy = dt - (cur.idle - prev.idle);
  return double.parse((busy / dt * 100).clamp(0, 100).toStringAsFixed(1));
}

({int total, int used})? parseMeminfo(String text) {
  int? kb(String key) {
    final m = RegExp('^$key:\\s+(\\d+) kB', multiLine: true).firstMatch(text);
    return m == null ? null : int.parse(m.group(1)!) * 1024;
  }

  final total = kb('MemTotal');
  final avail = kb('MemAvailable') ?? kb('MemFree');
  if (total == null || avail == null) return null;
  return (total: total, used: total - avail);
}

({double l1, double l5, double l15})? parseLoadavg(String text) {
  final p = text.trim().split(RegExp(r'\s+'));
  if (p.length < 3) return null;
  final v = p.take(3).map(double.tryParse).toList();
  if (v.any((e) => e == null)) return null;
  return (l1: v[0]!, l5: v[1]!, l15: v[2]!);
}

/// Total received/sent bytes over real interfaces (loopback and container
/// bridges are excluded so the figure is what crosses your internet link).
({int rx, int tx}) parseNetDev(String text) {
  var rx = 0, tx = 0;
  for (final line in text.split('\n').skip(2)) {
    final i = line.indexOf(':');
    if (i < 0) continue;
    final name = line.substring(0, i).trim();
    if (name == 'lo' || name.startsWith('docker') || name.startsWith('veth') ||
        name.startsWith('br-') || name.startsWith('tailscale') || name.startsWith('virbr')) {
      continue;
    }
    final f = line.substring(i + 1).trim().split(RegExp(r'\s+'));
    if (f.length < 9) continue;
    rx += int.tryParse(f[0]) ?? 0;
    tx += int.tryParse(f[8]) ?? 0;
  }
  return (rx: rx, tx: tx);
}

/// Picks the CPU package temperature when the zones are labelled, otherwise
/// the hottest zone. Input is (zone type, millidegrees C).
double? pickTemperature(List<(String, int)> zones) {
  if (zones.isEmpty) return null;
  final valid = zones.where((z) => z.$2 > -50000 && z.$2 < 150000).toList();
  if (valid.isEmpty) return null;
  final pref = valid.where((z) {
    final t = z.$1.toLowerCase();
    return t.contains('pkg') || t.contains('cpu') || t.contains('x86') || t.contains('coretemp');
  });
  final pool = pref.isNotEmpty ? pref : valid;
  final maxMilli = pool.map((z) => z.$2).reduce((a, b) => a > b ? a : b);
  return double.parse((maxMilli / 1000).toStringAsFixed(1));
}

/// Battery from the files of /sys/class/power_supply/BAT*. Energy-based
/// batteries report µWh; charge-based ones report µAh and need the voltage.
Map<String, Object?>? parseBattery(Map<String, String> f) {
  if (f.isEmpty) return null;
  double? num_(String k) => double.tryParse((f[k] ?? '').trim());
  final volts = num_('voltage_now') ?? num_('voltage_min_design');
  double? wh(String energyKey, String chargeKey) {
    final e = num_(energyKey);
    if (e != null) return e / 1e6;
    final c = num_(chargeKey);
    if (c != null && volts != null) return c / 1e6 * volts / 1e6;
    return null;
  }

  final full = wh('energy_full', 'charge_full');
  final design = wh('energy_full_design', 'charge_full_design');
  var power = num_('power_now');
  if (power == null) {
    final cur = num_('current_now');
    if (cur != null && volts != null) power = cur * volts / 1e6; // µA·µV → µW
  }
  return {
    'capacity_pct': num_('capacity')?.round(),
    'status': (f['status'] ?? '').trim(),
    'cycles': num_('cycle_count')?.round(),
    'energy_full_wh': full == null ? null : double.parse(full.toStringAsFixed(2)),
    'energy_design_wh': design == null ? null : double.parse(design.toStringAsFixed(2)),
    'power_w': power == null ? null : double.parse((power / 1e6).toStringAsFixed(1)),
  };
}

/// Parses `df -P -B1` output into the disks list, skipping pseudo filesystems.
List<Map<String, Object?>> parseDf(String text, {Set<String>? only}) {
  final out = <Map<String, Object?>>[];
  for (final line in text.split('\n').skip(1)) {
    final p = line.trim().split(RegExp(r'\s+'));
    if (p.length < 6) continue;
    final fs = p[0], mount = p.sublist(5).join(' ');
    if (fs == 'tmpfs' || fs == 'devtmpfs' || fs == 'overlay' || fs == 'shm' ||
        fs.startsWith('/dev/loop') || fs == 'none') {
      continue;
    }
    if (only != null && only.isNotEmpty && !only.contains(mount)) continue;
    final total = int.tryParse(p[1]), used = int.tryParse(p[2]);
    if (total == null || used == null || total == 0) continue;
    out.add({'mount': mount, 'used_bytes': used, 'total_bytes': total});
  }
  return out;
}

/// Reports mount points as the host sees them when the agent runs in a
/// container with the host's filesystem mounted under [prefix].
List<Map<String, Object?>> stripMountPrefix(List<Map<String, Object?>> disks, String prefix) {
  if (prefix.isEmpty) return disks;
  return [
    for (final d in disks)
      {
        ...d,
        'mount': () {
          final m = d['mount'] as String;
          if (m == prefix) return '/';
          return m.startsWith('$prefix/') ? m.substring(prefix.length) : m;
        }(),
      }
  ];
}

/// Real drives from the host's mount table (`/proc/1/mounts`): the system
/// disk and anything mounted from a block device, such as external drives.
/// Snap images, boot partitions and pooled views of the same drives are left
/// out, so no space is counted twice.
List<({String device, String mount})> parseMounts(String text) {
  final out = <({String device, String mount})>[];
  final seen = <String>{};
  for (final line in text.split('\n')) {
    final f = line.split(' ');
    if (f.length < 3) continue;
    final device = f[0], fsType = f[2];
    if (!device.startsWith('/dev/') || device.startsWith('/dev/loop')) continue;
    if (fsType == 'squashfs') continue;
    // The kernel writes spaces and tabs in paths as octal escapes.
    final mount = f[1].replaceAll(r'\040', ' ').replaceAll(r'\011', '\t');
    if (mount == '/boot' || mount.startsWith('/boot/')) continue;
    if (mount.startsWith('/var/lib/docker') || mount.startsWith('/var/lib/kubelet')) continue;
    if (!seen.add(device)) continue;
    out.add((device: device, mount: mount));
  }
  return out;
}

/// `system` for the root filesystem, `external` for drives mounted where
/// removable and pooled drives go, `internal` otherwise.
String diskKind(String mount) {
  if (mount == '/') return 'system';
  if (mount.startsWith('/mnt/') || mount.startsWith('/media/') || mount.startsWith('/run/media/')) {
    return 'external';
  }
  return 'internal';
}

/// Bytes per second between two readings of a cumulative counter. Null when
/// the counter restarted or no time passed.
double? byteRate(int previous, int current, Duration elapsed) {
  if (elapsed.inMilliseconds <= 0 || current < previous) return null;
  return double.parse(((current - previous) * 1000 / elapsed.inMilliseconds).toStringAsFixed(1));
}

/// Seconds since boot, from the first field of `/proc/uptime`.
int? parseUptime(String text) =>
    double.tryParse(text.trim().split(RegExp(r'\s+')).first)?.floor();

/// One process as read from `/proc/<pid>`. [ticks] is CPU time used since it
/// started; [started] tells a reused pid apart from the one seen last time.
class ProcStat {
  final int pid;
  final String name;
  final int ticks;
  final int started;
  final int uid;
  final int rssBytes;
  const ProcStat(this.pid, this.name, this.ticks, this.started, this.uid, this.rssBytes);
}

/// From `/proc/<pid>/stat` and `status`. Null for kernel threads (they have no
/// resident memory) and unreadable text. The command line is never read: it
/// can hold passwords.
ProcStat? parseProcess(int pid, String stat, String status) {
  // The name is in parentheses and may itself contain spaces and parentheses.
  final open = stat.indexOf('(');
  final close = stat.lastIndexOf(')');
  if (open < 0 || close <= open) return null;
  final f = stat.substring(close + 1).trim().split(' ');
  if (f.length < 20) return null;
  final utime = int.tryParse(f[11]), stime = int.tryParse(f[12]), start = int.tryParse(f[19]);
  final uid = RegExp(r'^Uid:\s+(\d+)', multiLine: true).firstMatch(status);
  final rss = RegExp(r'^VmRSS:\s+(\d+) kB', multiLine: true).firstMatch(status);
  if (utime == null || stime == null || start == null || uid == null || rss == null) return null;
  return ProcStat(pid, stat.substring(open + 1, close), utime + stime, start,
      int.parse(uid.group(1)!), int.parse(rss.group(1)!) * 1024);
}

/// uid to user name, from the host's `/etc/passwd`.
Map<int, String> parsePasswd(String text) => {
      for (final f in text.split('\n').map((l) => l.split(':')))
        if (f.length > 2 && int.tryParse(f[2]) != null) int.parse(f[2]): f[0],
    };

/// The busiest processes by CPU and by memory, at most [limit] of them.
/// CPU is a share of the whole machine, from the ticks used since [previous]
/// (keyed by pid) over [totalTicks] for all processors.
List<Map<String, Object?>> topProcesses(
  List<ProcStat> current,
  Map<int, ProcStat> previous,
  int totalTicks,
  Map<int, String> users, {
  int limit = 40,
}) {
  double cpu(ProcStat p) {
    final last = previous[p.pid];
    if (totalTicks <= 0 || last == null || last.started != p.started) return 0;
    return ((p.ticks - last.ticks) / totalTicks * 100).clamp(0, 100).toDouble();
  }

  final byCpu = [...current]..sort((a, b) => cpu(b).compareTo(cpu(a)));
  final byMemory = [...current]..sort((a, b) => b.rssBytes.compareTo(a.rssBytes));
  // Take from both lists in turn, so neither crowds out the other.
  final picked = <ProcStat>{};
  for (var i = 0; i < current.length && picked.length < limit; i++) {
    picked.add(byCpu[i]);
    if (picked.length < limit) picked.add(byMemory[i]);
  }
  return [
    for (final p in picked)
      {
        'pid': p.pid,
        'name': p.name,
        'user': users[p.uid] ?? '${p.uid}',
        'cpu_pct': double.parse(cpu(p).toStringAsFixed(1)),
        'rss_bytes': p.rssBytes,
      }
  ];
}
