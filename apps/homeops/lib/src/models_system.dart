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

/// This server's Tailscale node, as the host script saw it.
class TailnetServer {
  final String? name, dnsName, os, version, tailnet;
  final List<String> ips;
  final bool? online, magicDns, https;
  final DateTime? keyExpiry, offlineSince;
  final List<String> health;
  const TailnetServer({
    this.name,
    this.dnsName,
    this.os,
    this.version,
    this.tailnet,
    this.ips = const [],
    this.online,
    this.magicDns,
    this.https,
    this.keyExpiry,
    this.offlineSince,
    this.health = const [],
  });
  factory TailnetServer.fromJson(Map<String, dynamic> j) => TailnetServer(
        name: _optStr(j['name']),
        dnsName: _optStr(j['dns_name']),
        os: _optStr(j['os']),
        version: _optStr(j['version']),
        tailnet: _optStr(j['tailnet']),
        ips: [if (j['ips'] is List) for (final e in j['ips'] as List) if (e is String) e],
        online: j['online'] is bool ? j['online'] as bool : null,
        magicDns: j['magic_dns'] is bool ? j['magic_dns'] as bool : null,
        https: j['https'] is bool ? j['https'] as bool : null,
        keyExpiry: parseDateTime(j['key_expiry']),
        offlineSince: parseDateTime(j['offline_since']),
        health: [if (j['health'] is List) for (final e in j['health'] as List) if (e is String) e],
      );
}

/// A device paired with HomeOps, as seen on the tailnet.
class TailnetDevice {
  final String name;
  final String? os;
  final List<String> ips;

  /// direct, relay, idle or offline.
  final String connection;
  final bool online;
  final DateTime? lastSeen;
  const TailnetDevice({
    required this.name,
    this.os,
    this.ips = const [],
    this.connection = 'offline',
    this.online = false,
    this.lastSeen,
  });
  factory TailnetDevice.fromJson(Map<String, dynamic> j) => TailnetDevice(
        name: _optStr(j['name']) ?? 'Device',
        os: _optStr(j['os']),
        ips: [if (j['ips'] is List) for (final e in j['ips'] as List) if (e is String) e],
        connection: _str(j['connection']).isEmpty ? 'offline' : _str(j['connection']),
        online: j['online'] == true,
        lastSeen: parseDateTime(j['last_seen']),
      );
}

/// Server → Network.
class NetworkInfo {
  /// False when the server is older than the app and has no such page.
  final bool supported;
  final bool installed, outdated, stale;
  final DateTime? updatedAt;

  /// Running, Stopped, NeedsLogin, … or "not running" (no Tailscale container)
  /// or "unknown" (it did not answer).
  final String? state;
  final TailnetServer? server;
  final String? tailnetUrl, lanUrl;
  final int deviceCount, devicesOnline;

  /// Null for members: other people's devices are for admins.
  final List<TailnetDevice>? devices;
  const NetworkInfo({
    this.supported = true,
    this.installed = false,
    this.outdated = false,
    this.stale = false,
    this.updatedAt,
    this.state,
    this.server,
    this.tailnetUrl,
    this.lanUrl,
    this.deviceCount = 0,
    this.devicesOnline = 0,
    this.devices,
  });
  factory NetworkInfo.fromJson(Map<String, dynamic> j) => NetworkInfo(
        installed: j['installed'] == true,
        outdated: j['outdated'] == true,
        stale: j['stale'] == true,
        updatedAt: parseDateTime(j['updated_at']),
        state: _optStr(j['state']),
        server: j['server'] is Map
            ? TailnetServer.fromJson((j['server'] as Map).cast<String, dynamic>())
            : null,
        tailnetUrl: _optStr(j['tailnet_url']),
        lanUrl: _optStr(j['lan_url']),
        deviceCount: _int(j['device_count']),
        devicesOnline: _int(j['devices_online']),
        devices: j['devices'] is List ? _list(j['devices'], TailnetDevice.fromJson) : null,
      );
}

/// Server → Updates: what the host updater found and what it is doing.

class UpdateCommit {
  final String sha, subject;
  final DateTime? date;
  const UpdateCommit(this.sha, this.subject, this.date);
}

class UpdateCheck {
  final DateTime? checkedAt;
  final String? currentVersion, latestVersion, currentSha, latestSha, error;
  final int behind;
  final List<UpdateCommit> commits;
  final List<String> localChanges;
  final bool diverged;
  const UpdateCheck({
    this.checkedAt,
    this.currentVersion,
    this.latestVersion,
    this.currentSha,
    this.latestSha,
    this.error,
    this.behind = 0,
    this.commits = const [],
    this.localChanges = const [],
    this.diverged = false,
  });

  bool get available => error == null && behind > 0;

  factory UpdateCheck.fromJson(Map<String, dynamic> j) {
    Map<String, dynamic> side(Object? v) => v is Map ? v.cast<String, dynamic>() : const {};
    final cur = side(j['current']), latest = side(j['latest']);
    return UpdateCheck(
      checkedAt: parseDateTime(j['checked_at']),
      currentVersion: _optStr(cur['version']),
      currentSha: _optStr(cur['sha']),
      latestVersion: _optStr(latest['version']),
      latestSha: _optStr(latest['sha']),
      error: _optStr(j['error']),
      behind: _int(j['behind']),
      diverged: _int(j['ahead']) > 0,
      commits: _list(
          j['commits'],
          (c) => UpdateCommit(_str(c['sha']), _str(c['subject']), parseDateTime(c['date']))),
      localChanges: [
        if (j['local_changes'] is List)
          for (final c in j['local_changes'] as List)
            if (c is String) c
      ],
    );
  }
}

class UpdateStep {
  final String key, label, state; // pending, running, done, failed
  final String? detail;
  const UpdateStep(this.key, this.label, this.state, this.detail);
}

class UpdateRun {
  final String id, action, state; // running, succeeded, failed
  final DateTime? startedAt, finishedAt;
  final String? error, note, from, to;
  final bool rolledBack;
  final List<UpdateStep> steps;
  const UpdateRun({
    required this.id,
    required this.action,
    required this.state,
    this.startedAt,
    this.finishedAt,
    this.error,
    this.note,
    this.from,
    this.to,
    this.rolledBack = false,
    this.steps = const [],
  });

  bool get running => state == 'running';

  /// An update that found nothing to do: no build, no restart, nothing changed.
  bool get upToDate =>
      action == 'apply' &&
      state == 'succeeded' &&
      !steps.any((s) => s.key == 'build' && s.state == 'done');

  factory UpdateRun.fromJson(Map<String, dynamic> j) => UpdateRun(
        id: _str(j['id']),
        action: _str(j['action']),
        state: _str(j['state']),
        startedAt: parseDateTime(j['started_at']),
        finishedAt: parseDateTime(j['finished_at']),
        error: _optStr(j['error']),
        note: _optStr(j['note']),
        from: _optStr(j['from']),
        to: _optStr(j['to']),
        rolledBack: j['rolled_back'] == true,
        steps: _list(
            j['steps'],
            (s) => UpdateStep(
                _str(s['key']), _str(s['label']), _str(s['state']), _optStr(s['detail']))),
      );
}

class UpdateInfo {
  /// False when the server is older than the app and has no such page.
  final bool supported;
  final bool installed;
  final String? branch;
  final UpdateCheck? check;
  final UpdateRun? status;

  /// Newest first.
  final List<UpdateRun> history;
  const UpdateInfo({
    this.supported = true,
    this.installed = false,
    this.branch,
    this.check,
    this.status,
    this.history = const [],
  });

  factory UpdateInfo.fromJson(Map<String, dynamic> j) => UpdateInfo(
        installed: j['installed'] == true,
        branch: _optStr(j['branch']),
        check: j['check'] is Map ? UpdateCheck.fromJson((j['check'] as Map).cast()) : null,
        status: j['status'] is Map ? UpdateRun.fromJson((j['status'] as Map).cast()) : null,
        history: _list(j['history'], UpdateRun.fromJson),
      );
}
