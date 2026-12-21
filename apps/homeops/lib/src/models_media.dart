/// Models for the media library, host health, usage metrics and devices.
/// Plain data classes with defensive parsing (the server may add fields).
library;

double? _d(Object? v) => v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
int? _i(Object? v) => v is num ? v.toInt() : int.tryParse('${v ?? ''}');
DateTime? _t(Object? v) => v == null ? null : DateTime.tryParse(v.toString());

class MediaItem {
  final String id;
  final String ownerId;
  final String? ownerName;
  final String filename;
  final String mime;
  final String kind; // photo | video
  final String? sha256;
  final int sizeBytes;
  final DateTime takenAt;
  final String? folder;
  final String visibility; // shared | private

  const MediaItem({
    required this.id,
    required this.ownerId,
    this.ownerName,
    required this.filename,
    required this.mime,
    required this.kind,
    this.sha256,
    required this.sizeBytes,
    required this.takenAt,
    this.folder,
    required this.visibility,
  });

  bool get isPrivate => visibility == 'private';
  bool get isVideo => kind == 'video';

  factory MediaItem.fromJson(Map<String, dynamic> j) => MediaItem(
        id: j['id'].toString(),
        ownerId: j['owner_id'].toString(),
        ownerName: j['owner_name']?.toString(),
        filename: j['filename']?.toString() ?? '',
        mime: j['mime']?.toString() ?? '',
        kind: j['kind']?.toString() ?? 'photo',
        sha256: j['sha256']?.toString(),
        sizeBytes: _i(j['size_bytes']) ?? 0,
        takenAt: _t(j['taken_at']) ?? DateTime.fromMillisecondsSinceEpoch(0),
        folder: j['folder']?.toString(),
        visibility: j['visibility']?.toString() ?? 'shared',
      );

  MediaItem copyWith({String? visibility}) => MediaItem(
        id: id,
        ownerId: ownerId,
        ownerName: ownerName,
        filename: filename,
        mime: mime,
        kind: kind,
        sha256: sha256,
        sizeBytes: sizeBytes,
        takenAt: takenAt,
        folder: folder,
        visibility: visibility ?? this.visibility,
      );
}

class MediaPage {
  final List<MediaItem> items;
  final String? nextCursor;
  const MediaPage(this.items, this.nextCursor);

  factory MediaPage.fromJson(Map<String, dynamic> j) => MediaPage(
        (j['items'] as List? ?? const [])
            .map((e) => MediaItem.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
        j['next_cursor']?.toString(),
      );
}

class MediaSummary {
  final int count;
  final int sizeBytes;
  final List<({String folder, int count})> folders;
  const MediaSummary(this.count, this.sizeBytes, this.folders);

  factory MediaSummary.fromJson(Map<String, dynamic> j) => MediaSummary(
        _i(j['count']) ?? 0,
        _i(j['size_bytes']) ?? 0,
        [
          for (final f in (j['folders'] as List? ?? const []))
            (folder: (f as Map)['folder'].toString(), count: _i(f['count']) ?? 0)
        ],
      );
}

/// Result of asking the server to start (or resume) an upload.
class UploadTicket {
  final String status; // created | resumable | exists
  final String? uploadId;
  final String? mediaId;
  final int offset;
  final int chunkSize;
  const UploadTicket(this.status, this.uploadId, this.mediaId, this.offset, this.chunkSize);

  bool get exists => status == 'exists';

  factory UploadTicket.fromJson(Map<String, dynamic> j) => UploadTicket(
        j['status'].toString(),
        j['upload_id']?.toString(),
        j['id']?.toString(),
        _i(j['offset']) ?? 0,
        _i(j['chunk_size']) ?? 4 * 1024 * 1024,
      );
}

class BatteryInfo {
  final int? capacityPct;
  final String status;
  final int? cycles;
  final double? energyFullWh;
  final double? energyDesignWh;
  final double? powerW;
  final double? healthPct;
  const BatteryInfo({
    this.capacityPct,
    this.status = '',
    this.cycles,
    this.energyFullWh,
    this.energyDesignWh,
    this.powerW,
    this.healthPct,
  });

  factory BatteryInfo.fromJson(Map<String, dynamic> j) => BatteryInfo(
        capacityPct: _i(j['capacity_pct']),
        status: j['status']?.toString() ?? '',
        cycles: _i(j['cycles']),
        energyFullWh: _d(j['energy_full_wh']),
        energyDesignWh: _d(j['energy_design_wh']),
        powerW: _d(j['power_w']),
        healthPct: _d(j['health_pct']),
      );
}

class DiskInfo {
  final String mount;
  final int usedBytes;
  final int totalBytes;
  final String? device;

  /// system | external | internal
  final String? kind;
  const DiskInfo(this.mount, this.usedBytes, this.totalBytes, {this.device, this.kind});
  double get fraction => totalBytes == 0 ? 0 : usedBytes / totalBytes;

  String get title => switch (kind) {
        'system' => 'System drive',
        'external' => 'External drive',
        'internal' => 'Internal drive',
        _ => mount,
      };
}

class HealthSample {
  final DateTime ts;
  final bool stale;
  final double? cpuPct;
  final int? memUsedBytes;
  final int? memTotalBytes;
  final double? memPct;
  final double? load1, load5, load15;
  final double? tempC;
  final BatteryInfo? battery;
  final List<DiskInfo> disks;

  const HealthSample({
    required this.ts,
    required this.stale,
    this.cpuPct,
    this.memUsedBytes,
    this.memTotalBytes,
    this.memPct,
    this.load1,
    this.load5,
    this.load15,
    this.tempC,
    this.battery,
    this.disks = const [],
    this.uptimeSeconds,
    this.netRxBps,
    this.netTxBps,
    this.powerW,
    this.powerSource,
  });
  final int? uptimeSeconds;
  final double? netRxBps, netTxBps;
  final double? powerW;

  /// battery (whole machine) | processor (CPU and memory only)
  final String? powerSource;

  factory HealthSample.fromJson(Map<String, dynamic> j) => HealthSample(
        ts: _t(j['ts']) ?? DateTime.now(),
        stale: j['stale'] == true,
        cpuPct: _d(j['cpu_pct']),
        memUsedBytes: _i(j['mem_used_bytes']),
        memTotalBytes: _i(j['mem_total_bytes']),
        memPct: _d(j['mem_pct']),
        load1: _d(j['load1']),
        load5: _d(j['load5']),
        load15: _d(j['load15']),
        tempC: _d(j['temp_c']),
        battery: j['battery'] is Map
            ? BatteryInfo.fromJson((j['battery'] as Map).cast<String, dynamic>())
            : null,
        disks: [
          for (final d in (j['disks'] as List? ?? const []))
            DiskInfo((d as Map)['mount'].toString(), _i(d['used_bytes']) ?? 0, _i(d['total_bytes']) ?? 0,
                device: d['device']?.toString(), kind: d['kind']?.toString())
        ],
        uptimeSeconds: _i(j['uptime_s']),
        netRxBps: _d(j['net_rx_bps']),
        netTxBps: _d(j['net_tx_bps']),
        powerW: _d(j['power_w']),
        powerSource: j['power_source']?.toString(),
      );
}

/// SMART health of one physical drive.
class DriveHealth {
  final String device;
  final String? model;
  final int? sizeBytes;
  final String health; // ok | warning | failing | unknown
  final double? tempC;
  final int? powerOnHours;
  final int? reallocated;
  final int? pending;
  const DriveHealth({
    required this.device,
    this.model,
    this.sizeBytes,
    this.health = 'unknown',
    this.tempC,
    this.powerOnHours,
    this.reallocated,
    this.pending,
  });

  factory DriveHealth.fromJson(Map<String, dynamic> j) => DriveHealth(
        device: j['device'].toString(),
        model: j['model']?.toString(),
        sizeBytes: _i(j['size_bytes']),
        health: j['health']?.toString() ?? 'unknown',
        tempC: _d(j['temp_c']),
        powerOnHours: _i(j['power_on_hours']),
        reallocated: _i(j['reallocated']),
        pending: _i(j['pending']),
      );
}

/// The nightly database backup.
class BackupStatus {
  final bool? scheduled;
  final DateTime? lastRun;
  final DateTime? nextRun;
  final String? result;
  final DateTime? fileAt;
  final int? fileBytes;
  final int files;
  const BackupStatus({this.scheduled, this.lastRun, this.nextRun, this.result, this.fileAt, this.fileBytes, this.files = 0});

  factory BackupStatus.fromJson(Map<String, dynamic> j) => BackupStatus(
        scheduled: j['scheduled'] as bool?,
        lastRun: _t(j['last_run'])?.toLocal(),
        nextRun: _t(j['next_run'])?.toLocal(),
        result: j['result']?.toString(),
        fileAt: _t(j['file_at'])?.toLocal(),
        fileBytes: _i(j['file_bytes']),
        files: _i(j['files']) ?? 0,
      );
}

/// How the server is reached away from home.
class RemoteAccess {
  final String? state;
  final bool? online;
  final String? dnsName;
  final String? tailnetUrl;
  final String? lanUrl;
  final int pairedDevices;
  const RemoteAccess({this.state, this.online, this.dnsName, this.tailnetUrl, this.lanUrl, this.pairedDevices = 0});

  factory RemoteAccess.fromJson(Map<String, dynamic> j) => RemoteAccess(
        state: j['state']?.toString(),
        online: j['online'] as bool?,
        dnsName: j['dns_name']?.toString(),
        tailnetUrl: j['tailnet_url']?.toString(),
        lanUrl: j['lan_url']?.toString(),
        pairedDevices: _i(j['paired_devices']) ?? 0,
      );
}

class HostHealth {
  final String? hostName;
  final HealthSample? latest;
  final List<double> cpuSeries;
  final List<double> loadSeries;
  final List<double> memSeries, tempSeries, netSeries, powerSeries;
  final List<DriveHealth> drives;
  final BackupStatus? backup;
  final RemoteAccess? remote;

  const HostHealth(
    this.hostName,
    this.latest,
    this.cpuSeries,
    this.loadSeries, {
    this.memSeries = const [],
    this.tempSeries = const [],
    this.netSeries = const [],
    this.powerSeries = const [],
    this.drives = const [],
    this.backup,
    this.remote,
  });

  factory HostHealth.fromJson(Map<String, dynamic> j) {
    final series = (j['series'] as List? ?? const []).cast<Map>();
    List<double> points(String key) => [
          for (final s in series)
            if (_d(s[key]) != null) _d(s[key])!
        ];
    return HostHealth(
      memSeries: points('mem_used_bytes'),
      tempSeries: points('temp_c'),
      netSeries: points('net_bps'),
      powerSeries: points('power_w'),
      drives: [
        for (final d in (j['drives'] as List? ?? const []))
          DriveHealth.fromJson((d as Map).cast<String, dynamic>())
      ],
      backup: j['backup'] is Map ? BackupStatus.fromJson((j['backup'] as Map).cast<String, dynamic>()) : null,
      remote: j['remote'] is Map ? RemoteAccess.fromJson((j['remote'] as Map).cast<String, dynamic>()) : null,
      (j['host'] as Map?)?['name']?.toString(),
      j['latest'] is Map ? HealthSample.fromJson((j['latest'] as Map).cast<String, dynamic>()) : null,
      [for (final s in series) if (_d(s['cpu_pct']) != null) _d(s['cpu_pct'])!],
      [for (final s in series) if (_d(s['load1']) != null) _d(s['load1'])!],
    );
  }
}

class UsagePeriod {
  final DateTime start;
  final double value;
  final bool current;
  final bool estimated;
  const UsagePeriod(this.start, this.value, this.current, this.estimated);
}

class UsageCurrent {
  final double value;
  final double projected;
  final double? previous;
  final double? deltaPct;
  final double? average;
  final bool overThreshold;
  const UsageCurrent(this.value, this.projected, this.previous, this.deltaPct, this.average, this.overThreshold);

  factory UsageCurrent.fromJson(Map<String, dynamic> j) => UsageCurrent(
        _d(j['value']) ?? 0,
        _d(j['projected']) ?? 0,
        _d(j['previous']),
        _d(j['delta_pct']),
        _d(j['average']),
        j['over_threshold'] == true,
      );
}

class UsageMetric {
  final String id;
  final String key;
  final String name;
  final String unit;
  final String source; // plug | server_power | net_counters | storage | bills | manual
  final int cycleDay;
  final int historyMonths;
  final double? alertThreshold;
  final bool isDefault;
  final bool configured;
  final String? plugKind;
  final String? plugUrl;
  final UsageCurrent? current;

  const UsageMetric({
    required this.id,
    required this.key,
    required this.name,
    required this.unit,
    required this.source,
    required this.cycleDay,
    required this.historyMonths,
    this.alertThreshold,
    this.isDefault = false,
    this.configured = true,
    this.plugKind,
    this.plugUrl,
    this.current,
  });

  /// Where the numbers come from, in words.
  String get sourceLabel => switch (source) {
        'plug' => 'Smart plug · real kWh',
        'server_power' => 'The server’s processor sensor, not the whole house',
        'net_counters' => 'All network traffic in and out of the server',
        'storage' => 'New photos, videos and receipts',
        'bills' => 'From your HomeOps bills',
        _ => 'Manual readings',
      };

  factory UsageMetric.fromJson(Map<String, dynamic> j) => UsageMetric(
        id: j['id'].toString(),
        key: j['key'].toString(),
        name: j['name'].toString(),
        unit: j['unit'].toString(),
        source: j['source'].toString(),
        cycleDay: _i(j['cycle_day']) ?? 1,
        historyMonths: _i(j['history_months']) ?? 6,
        alertThreshold: _d(j['alert_threshold']),
        isDefault: j['is_default'] == true,
        configured: j['configured'] != false,
        plugKind: j['plug_kind']?.toString(),
        plugUrl: j['plug_url']?.toString(),
        current: j['current'] is Map ? UsageCurrent.fromJson((j['current'] as Map).cast<String, dynamic>()) : null,
      );
}

class UsageSeries {
  final UsageMetric metric;
  final List<UsagePeriod> periods;
  final UsageCurrent current;
  const UsageSeries(this.metric, this.periods, this.current);

  factory UsageSeries.fromJson(Map<String, dynamic> j) => UsageSeries(
        UsageMetric.fromJson((j['metric'] as Map).cast<String, dynamic>()),
        [
          for (final p in (j['periods'] as List? ?? const []))
            UsagePeriod(
              DateTime.parse((p as Map)['start'].toString()),
              _d(p['value']) ?? 0,
              p['current'] == true,
              p['estimated'] == true,
            )
        ],
        UsageCurrent.fromJson((j['current'] as Map).cast<String, dynamic>()),
      );
}

class DeviceInfo {
  final String id;
  final String name;
  final String platform;
  final String? userName;
  final DateTime? lastSeenAt;
  const DeviceInfo(this.id, this.name, this.platform, this.userName, this.lastSeenAt);

  factory DeviceInfo.fromJson(Map<String, dynamic> j) => DeviceInfo(
        j['id'].toString(),
        j['name'].toString(),
        j['platform'].toString(),
        j['user_name']?.toString(),
        _t(j['last_seen_at']),
      );
}

/// What an admin shows (as a QR code) so a new device can join.
class PairingOffer {
  final String code;
  final DateTime expiresAt;
  final bool tailnetEnabled;
  final String qrPayload;
  const PairingOffer(this.code, this.expiresAt, this.tailnetEnabled, this.qrPayload);

  factory PairingOffer.fromJson(Map<String, dynamic> j) => PairingOffer(
        j['pairing_code'].toString(),
        _t(j['expires_at']) ?? DateTime.now(),
        j['tailnet_enabled'] == true,
        j['qr_payload'].toString(),
      );
}

// ------------------------------------------------------------- storage pool

class StorageDisk {
  final String id;
  final bool online;
  final int? totalBytes;
  final int? usedBytes;
  const StorageDisk(this.id, this.online, this.totalBytes, this.usedBytes);

  factory StorageDisk.fromJson(Map<String, dynamic> j) => StorageDisk(
      j['id'].toString(), j['online'] == true, _i(j['total_bytes']), _i(j['used_bytes']));
}

class StorageStatus {
  final bool configured;
  final String status; // ok | degraded | offline
  final int totalBytes;
  final int usedBytes;
  final List<StorageDisk> disks;
  const StorageStatus(this.configured, this.status, this.totalBytes, this.usedBytes, this.disks);

  factory StorageStatus.fromJson(Map<String, dynamic> j) => StorageStatus(
        j['configured'] == true,
        j['status']?.toString() ?? 'ok',
        _i(j['total_bytes']) ?? 0,
        _i(j['used_bytes']) ?? 0,
        [
          for (final d in j['disks'] as List? ?? const [])
            StorageDisk.fromJson((d as Map).cast<String, dynamic>())
        ],
      );
}

class StorageTotal {
  final String label;
  final int count;
  final int bytes;
  const StorageTotal(this.label, this.count, this.bytes);
}

class StorageUsage {
  final List<StorageTotal> byType; // label is photo | video | receipt | backup
  final List<StorageTotal> byMember;
  const StorageUsage(this.byType, this.byMember);

  factory StorageUsage.fromJson(Map<String, dynamic> j) {
    List<StorageTotal> totals(String key, String label) => [
          for (final r in (j[key] as List? ?? const []).cast<Map>())
            StorageTotal('${r[label]}', _i(r['count']) ?? 0, _i(r['bytes']) ?? 0)
        ];
    return StorageUsage(totals('by_type', 'type'), totals('by_member', 'name'));
  }
}

class StorageFile {
  final String id;
  final String type; // photo | video | receipt | backup
  final String name;
  final int sizeBytes;
  final String? ownerName;
  final String? diskId; // null when its drive is not connected
  const StorageFile(this.id, this.type, this.name, this.sizeBytes, this.ownerName, this.diskId);

  factory StorageFile.fromJson(Map<String, dynamic> j) => StorageFile(
      j['id'].toString(),
      j['type'].toString(),
      j['name'].toString(),
      _i(j['size_bytes']) ?? 0,
      j['owner_name']?.toString(),
      j['disk_id']?.toString());
}

class StorageFilePage {
  final List<StorageFile> items;
  final String? nextCursor;
  const StorageFilePage(this.items, this.nextCursor);

  factory StorageFilePage.fromJson(Map<String, dynamic> j) => StorageFilePage([
        for (final f in j['items'] as List? ?? const [])
          StorageFile.fromJson((f as Map).cast<String, dynamic>())
      ], j['next_cursor']?.toString());
}
