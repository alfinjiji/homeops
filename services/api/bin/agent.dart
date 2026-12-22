import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/src/agent_metrics.dart';

/// homeops-agent: samples the host (CPU, memory, load, temperature, battery,
/// drives, network, uptime, busiest processes) every few seconds and pushes it
/// to the API. It
/// runs on the host or in a container with /proc, /sys and / mounted
/// read-only.
///
/// Environment: HOMEOPS_API_URL, AGENT_TOKEN (required); HOSTNAME_LABEL,
/// PROC_ROOT (/proc), SYS_ROOT (/sys), HOST_ROOT_PREFIX (where the host's /
/// is mounted), DISK_PATHS (comma list; default: every mounted drive),
/// HOST_STATUS_FILE (written by infra/host/homeops-hostinfo), SAMPLE_SECONDS
/// (10).
String? _read(String path) {
  try {
    return File(path).readAsStringSync();
  } catch (_) {
    return null;
  }
}

/// Runs `df` for one path. A failing drive can leave it stuck, so it is killed
/// after a few seconds instead of stalling every later sample.
Future<String> _df(String path) async {
  try {
    final p = await Process.start('df', ['-P', '-B1', path]);
    final out = p.stdout.transform(utf8.decoder).join();
    unawaited(p.stderr.drain<void>());
    await p.exitCode.timeout(const Duration(seconds: 3));
    return await out.timeout(const Duration(seconds: 1));
  } on TimeoutException {
    stderr.writeln('df timed out on $path');
    return '';
  } catch (_) {
    return '';
  }
}

/// The host status report, or null when it is missing or stale.
Map<String, Object?>? _hostStatus(String path) {
  try {
    final j = jsonDecode(File(path).readAsStringSync()) as Map;
    final at = DateTime.parse(j['updated_at'].toString());
    if (DateTime.now().toUtc().difference(at) > const Duration(minutes: 5)) return null;
    return j.cast<String, Object?>();
  } catch (_) {
    return null;
  }
}

Future<void> main() async {
  final env = Platform.environment;
  final api = env['HOMEOPS_API_URL'];
  final token = env['AGENT_TOKEN'];
  if (api == null || api.isEmpty || token == null || token.isEmpty) {
    stderr.writeln('HOMEOPS_API_URL and AGENT_TOKEN must be set');
    exit(64);
  }
  final proc = env['PROC_ROOT'] ?? '/proc';
  final sys = env['SYS_ROOT'] ?? '/sys';
  final label = env['HOSTNAME_LABEL'] ?? (_read('$proc/sys/kernel/hostname')?.trim() ?? Platform.localHostname);
  final diskPaths = (env['DISK_PATHS'] ?? '').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  final hostPrefix = env['HOST_ROOT_PREFIX'] ?? '';
  final statusFile = env['HOST_STATUS_FILE'] ?? '$hostPrefix/var/lib/homeops/status.json';
  final every = Duration(seconds: int.tryParse(env['SAMPLE_SECONDS'] ?? '') ?? 10);
  final client = http.Client();
  CpuTimes? prevCpu = parseCpuStat(_read('$proc/stat') ?? '');
  ({int rx, int tx, DateTime at})? prevNet;
  var prevProcs = <int, ProcStat>{};
  var prevProcTotal = prevCpu?.total;

  /// The host's network counters. `$proc/net` points at the reader's own
  /// network namespace, which in a container is only the container's traffic;
  /// process 1 is in the host's.
  String netDev() => _read('$proc/1/net/dev') ?? _read('$proc/net/dev') ?? '';

  Future<List<Map<String, Object?>>> disks() async {
    final List<({String path, String mount, String? device})> wanted = diskPaths.isNotEmpty
        ? [for (final p in diskPaths) (path: p, mount: p, device: null)]
        : [
            for (final m in parseMounts(_read('$proc/1/mounts') ?? _read('$proc/mounts') ?? ''))
              (path: m.mount == '/' && hostPrefix.isNotEmpty ? hostPrefix : '$hostPrefix${m.mount}',
               mount: m.mount, device: m.device)
          ];
    final out = <Map<String, Object?>>[];
    for (final w in wanted) {
      final sizes = parseDf(await _df(w.path));
      if (sizes.isEmpty) continue;
      final mount = stripMountPrefix([sizes.first], hostPrefix).first['mount'] as String;
      // A drive that is not visible in here reports its parent filesystem.
      if (w.device != null && mount != w.mount) continue;
      out.add({
        ...sizes.first,
        'mount': mount,
        if (w.device != null) 'device': w.device,
        'kind': diskKind(mount),
      });
    }
    return out;
  }

  /// Every process on the host. One that exits while being read is skipped.
  List<ProcStat> readProcesses() {
    final out = <ProcStat>[];
    try {
      for (final d in Directory(proc).listSync(followLinks: false).whereType<Directory>()) {
        final pid = int.tryParse(d.path.substring(d.path.lastIndexOf('/') + 1));
        if (pid == null) continue;
        final p = parseProcess(pid, _read('${d.path}/stat') ?? '', _read('${d.path}/status') ?? '');
        if (p != null) out.add(p);
      }
    } on FileSystemException catch (e) {
      stderr.writeln('process list failed: ${e.message}');
    }
    return out;
  }

  List<Map<String, Object?>> processes(CpuTimes? cpu) {
    final current = readProcesses();
    final ticks = cpu != null && prevProcTotal != null ? cpu.total - prevProcTotal! : 0;
    final top = topProcesses(
        current, prevProcs, ticks, parsePasswd(_read('$hostPrefix/etc/passwd') ?? ''));
    prevProcs = {for (final p in current) p.pid: p};
    prevProcTotal = cpu?.total;
    return top;
  }

  Future<Map<String, Object?>> sample() async {
    final cur = parseCpuStat(_read('$proc/stat') ?? '');
    final cpu = cpuPercent(prevCpu, cur);
    prevCpu = cur;
    final mem = parseMeminfo(_read('$proc/meminfo') ?? '');
    final load = parseLoadavg(_read('$proc/loadavg') ?? '');
    final net = parseNetDev(netDev());
    final now = DateTime.now();
    final last = prevNet;
    prevNet = (rx: net.rx, tx: net.tx, at: now);

    final zones = <(String, int)>[];
    final tz = Directory('$sys/class/thermal');
    if (tz.existsSync()) {
      for (final z in tz.listSync().whereType<Directory>().where((d) => d.path.contains('thermal_zone'))) {
        final t = int.tryParse((_read('${z.path}/temp') ?? '').trim());
        if (t != null) zones.add(((_read('${z.path}/type') ?? '').trim(), t));
      }
    }

    Map<String, Object?>? battery;
    final ps = Directory('$sys/class/power_supply');
    if (ps.existsSync()) {
      for (final d in ps.listSync().whereType<Directory>().where((d) => d.uri.pathSegments.where((s) => s.isNotEmpty).last.startsWith('BAT'))) {
        final files = <String, String>{};
        for (final k in ['capacity', 'status', 'cycle_count', 'energy_full', 'energy_full_design', 'charge_full',
                         'charge_full_design', 'power_now', 'current_now', 'voltage_now', 'voltage_min_design']) {
          final v = _read('${d.path}/$k');
          if (v != null) files[k] = v;
        }
        battery = parseBattery(files);
        break;
      }
    }

    return {
      'hostname': label,
      'cpu_pct': cpu,
      if (mem != null) ...{'mem_used_bytes': mem.used, 'mem_total_bytes': mem.total},
      if (load != null) ...{'load1': load.l1, 'load5': load.l5, 'load15': load.l15},
      'temp_c': pickTemperature(zones),
      'battery': battery,
      'disks': await disks(),
      'net_rx_bytes': net.rx,
      'net_tx_bytes': net.tx,
      if (last != null) ...{
        'net_rx_bps': byteRate(last.rx, net.rx, now.difference(last.at)),
        'net_tx_bps': byteRate(last.tx, net.tx, now.difference(last.at)),
      },
      'uptime_s': parseUptime(_read('$proc/uptime') ?? ''),
      'host_status': _hostStatus(statusFile),
      'processes': processes(cur),
    };
  }

  processes(prevCpu); // first reading, so the first sample has CPU figures
  var busy = false;
  Future<void> push() async {
    if (busy) return; // a slow sample must not pile up behind itself
    busy = true;
    try {
      final res = await client
          .post(Uri.parse('$api/agent/samples'),
              headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
              body: jsonEncode(await sample()))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 202) stderr.writeln('API answered ${res.statusCode}: ${res.body}');
    } catch (e) {
      stderr.writeln('push failed: $e');
    } finally {
      busy = false;
    }
  }

  stderr.writeln('homeops-agent sampling $label every ${every.inSeconds}s');
  await Future<void>.delayed(const Duration(seconds: 2)); // first CPU delta
  await push();
  Timer.periodic(every, (_) => unawaited(push()));
}
