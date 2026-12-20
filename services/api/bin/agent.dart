import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../lib/src/agent_metrics.dart';

/// homeops-agent: samples the host (CPU, memory, load, temperature, battery,
/// disks, network) once a minute and pushes it to the API. It runs on the
/// host or in a container with /proc and /sys mounted read-only.
///
/// Environment: HOMEOPS_API_URL, AGENT_TOKEN (required); HOSTNAME_LABEL,
/// PROC_ROOT (/proc), SYS_ROOT (/sys), DISK_PATHS (comma list, default /),
/// HOST_ROOT_PREFIX (stripped from reported mount points),
/// SAMPLE_SECONDS (60).
String? _read(String path) {
  try {
    return File(path).readAsStringSync();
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
  final diskPaths = (env['DISK_PATHS'] ?? '/').split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
  final hostPrefix = env['HOST_ROOT_PREFIX'] ?? '';
  final every = Duration(seconds: int.tryParse(env['SAMPLE_SECONDS'] ?? '') ?? 60);
  final client = http.Client();
  CpuTimes? prev = parseCpuStat(_read('$proc/stat') ?? '');

  Future<Map<String, Object?>> sample() async {
    final cur = parseCpuStat(_read('$proc/stat') ?? '');
    final cpu = cpuPercent(prev, cur);
    prev = cur;
    final mem = parseMeminfo(_read('$proc/meminfo') ?? '');
    final load = parseLoadavg(_read('$proc/loadavg') ?? '');
    final net = parseNetDev(_read('$proc/net/dev') ?? '');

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

    var disks = <Map<String, Object?>>[];
    try {
      // df exits non-zero when one path is missing but still reports the rest.
      final r = await Process.run('df', ['-P', '-B1', ...diskPaths]);
      disks = stripMountPrefix(parseDf(r.stdout as String), hostPrefix);
    } catch (_) {}

    return {
      'hostname': label,
      'cpu_pct': cpu,
      if (mem != null) ...{'mem_used_bytes': mem.used, 'mem_total_bytes': mem.total},
      if (load != null) ...{'load1': load.l1, 'load5': load.l5, 'load15': load.l15},
      'temp_c': pickTemperature(zones),
      'battery': battery,
      'disks': disks,
      'net_rx_bytes': net.rx,
      'net_tx_bytes': net.tx,
    };
  }

  Future<void> push() async {
    try {
      final res = await client
          .post(Uri.parse('$api/agent/samples'),
              headers: {'authorization': 'Bearer $token', 'content-type': 'application/json'},
              body: jsonEncode(await sample()))
          .timeout(const Duration(seconds: 15));
      if (res.statusCode != 202) stderr.writeln('API answered ${res.statusCode}: ${res.body}');
    } catch (e) {
      stderr.writeln('push failed: $e');
    }
  }

  stderr.writeln('homeops-agent sampling $label every ${every.inSeconds}s');
  await Future<void>.delayed(const Duration(seconds: 2)); // first CPU delta
  await push();
  Timer.periodic(every, (_) => unawaited(push()));
}
