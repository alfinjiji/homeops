import 'format.dart';

/// Server → System and Tasks, as reported by the scripts in `infra/host`.

int _int(Object? v) => v is num ? v.toInt() : 0;
int? _optInt(Object? v) => v is num ? v.toInt() : null;
String _str(Object? v) => v is String ? v : '';
String? _optStr(Object? v) => v is String && v.isNotEmpty ? v : null;

List<T> _list<T>(Object? v, T Function(Map<String, dynamic>) from) => [
      if (v is List)
        for (final e in v)
          if (e is Map) from(e.cast<String, dynamic>())
    ];

class ServerDrive {
  final String name;
  final String? model;
  final int sizeBytes;
  final String type; // ssd, hdd, usb
  const ServerDrive(this.name, this.model, this.sizeBytes, this.type);
  factory ServerDrive.fromJson(Map<String, dynamic> j) => ServerDrive(
      _str(j['name']), _optStr(j['model']), _int(j['size_bytes']), _str(j['type']));
}

class ServerSpecs {
  final String? model, cpu, os, kernel, dockerVersion;
  final int? cores, memoryBytes, swapBytes, uptimeSeconds;
  final List<ServerDrive> drives;
  final List<String> addresses;
  const ServerSpecs({
    this.model,
    this.cpu,
    this.cores,
    this.memoryBytes,
    this.swapBytes,
    this.os,
    this.kernel,
    this.dockerVersion,
    this.uptimeSeconds,
    this.drives = const [],
    this.addresses = const [],
  });
  factory ServerSpecs.fromJson(Map<String, dynamic> j) => ServerSpecs(
        model: _optStr(j['model']),
        cpu: _optStr(j['cpu']),
        cores: _optInt(j['cores']),
        memoryBytes: _optInt(j['memory_bytes']),
        swapBytes: _optInt(j['swap_bytes']),
        os: _optStr(j['os']),
        kernel: _optStr(j['kernel']),
        dockerVersion: _optStr(j['docker_version']),
        uptimeSeconds: _optInt(j['uptime_s']),
        drives: _list(j['drives'], ServerDrive.fromJson),
        addresses: _list(j['addresses'], (a) => _str(a['address'])),
      );
}

/// A named size: a drive category, a piece of advice or one thing to remove.
class SizedItem {
  final String name;
  final int bytes;
  const SizedItem(this.name, this.bytes);
  factory SizedItem.fromJson(Map<String, dynamic> j) =>
      SizedItem(_str(j['name'] ?? j['key']), _int(j['bytes']));
}

class DriveUse {
  final int totalBytes, usedBytes, freeBytes;
  final List<SizedItem> categories;
  final DateTime? scannedAt;
  const DriveUse(this.totalBytes, this.usedBytes, this.freeBytes, this.categories, this.scannedAt);
  factory DriveUse.fromJson(Map<String, dynamic> j) => DriveUse(
        _int(j['total_bytes']),
        _int(j['used_bytes']),
        _int(j['free_bytes']),
        _list(j['categories'], SizedItem.fromJson),
        parseDateTime(j['scanned_at']),
      );
}

class CleanupOption {
  final String id;
  final int bytes;
  final List<SizedItem> items;
  const CleanupOption(this.id, this.bytes, this.items);
  factory CleanupOption.fromJson(Map<String, dynamic> j) =>
      CleanupOption(_str(j['id']), _int(j['bytes']), _list(j['items'], SizedItem.fromJson));
}

class CleanupJob {
  final String id, action, status; // requested, succeeded, failed
  final String? detail, actor;
  final int? freedBytes;
  final DateTime? createdAt, finishedAt;
  const CleanupJob(this.id, this.action, this.status,
      {this.detail, this.actor, this.freedBytes, this.createdAt, this.finishedAt});
  bool get running => status == 'requested';
  factory CleanupJob.fromJson(Map<String, dynamic> j) => CleanupJob(
        _str(j['id']),
        _str(j['action']),
        _str(j['status']),
        detail: _optStr(j['detail']),
        actor: _optStr(j['actor']),
        freedBytes: _optInt(j['freed_bytes']),
        createdAt: parseDateTime(j['created_at']),
        finishedAt: parseDateTime(j['finished_at']),
      );
}

class SystemInfo {
  /// False when the server is older than the app and has no such page.
  final bool supported;
  final bool installed, outdated;
  final DateTime? updatedAt;
  final ServerSpecs? specs;
  final DriveUse? drive;
  final List<SizedItem> advice;
  final List<CleanupOption> cleanup;

  /// Newest first.
  final List<CleanupJob> jobs;
  const SystemInfo({
    this.supported = true,
    this.installed = false,
    this.outdated = false,
    this.updatedAt,
    this.specs,
    this.drive,
    this.advice = const [],
    this.cleanup = const [],
    this.jobs = const [],
  });
  factory SystemInfo.fromJson(Map<String, dynamic> j) => SystemInfo(
        installed: j['installed'] == true,
        outdated: j['outdated'] == true,
        updatedAt: parseDateTime(j['updated_at']),
        specs: j['specs'] is Map
            ? ServerSpecs.fromJson((j['specs'] as Map).cast<String, dynamic>())
            : null,
        drive: j['drive'] is Map
            ? DriveUse.fromJson((j['drive'] as Map).cast<String, dynamic>())
            : null,
        advice: _list(j['advice'], SizedItem.fromJson),
        cleanup: _list(j['cleanup'], CleanupOption.fromJson),
        jobs: _list(j['jobs'], CleanupJob.fromJson),
      );
}

class ProcessInfo {
  final int pid;
  final String name, user;
  final double cpuPct;
  final int rssBytes;
  const ProcessInfo(this.pid, this.name, this.user, this.cpuPct, this.rssBytes);
  factory ProcessInfo.fromJson(Map<String, dynamic> j) => ProcessInfo(
      _int(j['pid']),
      _str(j['name']),
      _str(j['user']),
      j['cpu_pct'] is num ? (j['cpu_pct'] as num).toDouble() : 0,
      _int(j['rss_bytes']));
}

class SystemService {
  final String name, description, state, sub;
  final List<String> log;
  const SystemService(this.name, this.description, this.state, this.sub, [this.log = const []]);
  bool get failed => state == 'failed';
  factory SystemService.fromJson(Map<String, dynamic> j) => SystemService(
        _str(j['name']),
        _str(j['description']),
        _str(j['state']),
        _str(j['sub']),
        [if (j['log'] is List) for (final l in j['log'] as List) '$l'],
      );
}

class ScheduledTimer {
  final String name, unit;
  final String? result;
  final DateTime? lastRun, nextRun;
  const ScheduledTimer(this.name, this.unit, {this.result, this.lastRun, this.nextRun});
  bool get failed => result != null && result != 'success';
  factory ScheduledTimer.fromJson(Map<String, dynamic> j) => ScheduledTimer(
        _str(j['name']),
        _str(j['unit']),
        result: _optStr(j['result']),
        lastRun: parseDateTime(j['last_run']),
        nextRun: parseDateTime(j['next_run']),
      );
}

class CronJob {
  final String schedule, user, program;
  const CronJob(this.schedule, this.user, this.program);
  factory CronJob.fromJson(Map<String, dynamic> j) =>
      CronJob(_str(j['schedule']), _str(j['user']), _str(j['program']));
}

class TasksInfo {
  final bool supported, installed, outdated;
  final DateTime? updatedAt;

  /// Null when the health agent is not reporting.
  final List<ProcessInfo>? processes;
  final List<SystemService> services;
  final List<ScheduledTimer> timers;
  final List<CronJob> cron;
  const TasksInfo({
    this.supported = true,
    this.installed = false,
    this.outdated = false,
    this.updatedAt,
    this.processes,
    this.services = const [],
    this.timers = const [],
    this.cron = const [],
  });
  factory TasksInfo.fromJson(Map<String, dynamic> j) => TasksInfo(
        installed: j['installed'] == true,
        outdated: j['outdated'] == true,
        updatedAt: parseDateTime(j['updated_at']),
        processes: j['processes'] is List ? _list(j['processes'], ProcessInfo.fromJson) : null,
        services: _list(j['services'], SystemService.fromJson),
        timers: _list(j['timers'], ScheduledTimer.fromJson),
        cron: _list(j['cron'], CronJob.fromJson),
      );
}
