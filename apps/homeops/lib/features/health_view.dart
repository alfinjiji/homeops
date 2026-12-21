import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/charts.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Live host health: processor, memory, temperature, load, network, power,
/// drives, backup, remote access and battery.
class HealthView extends StatelessWidget {
  final ApiClient api;
  const HealthView({super.key, required this.api});

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<HostHealth>(
      load: api.getHostHealth,
      interval: const Duration(seconds: 5),
      builder: (context, h, live) {
        if (h.latest == null) {
          return const EmptyState(
            icon: Icons.monitor_heart_outlined,
            title: 'No health data yet',
            message:
                'Start the host agent (docker compose --profile health up -d) and readings will appear within a minute.',
          );
        }
        return _Health(h, live);
      },
    );
  }
}

String _rate(double? bytesPerSecond) => bytesPerSecond == null
    ? '—'
    : '${formatBytes(bytesPerSecond.round())}/s';

class _Health extends StatelessWidget {
  final HostHealth h;
  final LiveState live;
  const _Health(this.h, this.live);

  @override
  Widget build(BuildContext context) {
    final s = h.latest!;
    final colors = context.colors;
    Color level(double? v, double warn, double crit) => v == null
        ? colors.muted
        : v >= crit
            ? colors.danger
            : v >= warn
                ? colors.warning
                : colors.success;

    final offline = s.stale || live.error != null;
    return PageList(children: [
      PageHeader(
        title: h.hostName ?? 'Home server',
        subtitle: [
          if (live.error != null)
            'Connection lost · last update ${agoLabel(live.updatedAt, DateTime.now())}'
          else if (s.stale)
            'The agent stopped reporting · last reading ${agoLabel(s.ts.toLocal(), DateTime.now())}'
          else
            'Live',
          if (s.uptimeSeconds != null && !s.stale) 'up ${formatUptime(s.uptimeSeconds!)}',
        ].join(' · '),
        actions: [
          StatusPill(
            label: offline ? 'Offline' : 'Live',
            color: offline ? colors.warning : colors.success,
          ),
          IconButton.outlined(
            onPressed: live.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      const SizedBox(height: 14),
      StatGrid(columns: const [3, 2], children: [
        _Stat(
          'CPU',
          s.cpuPct == null ? '—' : '${s.cpuPct!.toStringAsFixed(0)}%',
          level(s.cpuPct, 70, 90),
          sub: s.load1 == null ? null : 'load ${s.load1!.toStringAsFixed(2)}',
          spark: h.cpuSeries,
          minSpan: 20,
        ),
        _Stat(
          'Memory',
          s.memPct == null ? '—' : '${s.memPct!.toStringAsFixed(0)}%',
          level(s.memPct, 80, 92),
          sub: s.memUsedBytes == null
              ? null
              : '${formatBytes(s.memUsedBytes!)} of ${formatBytes(s.memTotalBytes ?? 0)}',
          spark: h.memSeries,
          minSpan: (s.memTotalBytes ?? 0) / 10,
        ),
        _Stat(
          'Temperature',
          s.tempC == null ? '—' : '${s.tempC!.toStringAsFixed(0)}°C',
          level(s.tempC, 70, 85),
          sub: s.tempC == null ? 'No sensor' : 'Processor',
          spark: h.tempSeries,
          minSpan: 10,
        ),
        _Stat(
          'Load',
          s.load1 == null ? '—' : s.load1!.toStringAsFixed(2),
          colors.info,
          sub: s.load5 == null
              ? null
              : '5 min ${s.load5!.toStringAsFixed(2)} · 15 min ${s.load15?.toStringAsFixed(2) ?? '—'}',
          spark: h.loadSeries,
          minSpan: 1,
        ),
        _Stat(
          'Network',
          _rate(s.netRxBps),
          colors.info,
          sub: 'down · up ${_rate(s.netTxBps)}',
          spark: h.netSeries,
          minSpan: 10000,
        ),
        _Stat(
          'Power',
          s.powerW == null ? '—' : '${s.powerW!.toStringAsFixed(1)} W',
          colors.info,
          sub: switch (s.powerSource) {
            'battery' => 'Whole server, on battery',
            'processor' => 'Processor and memory',
            _ => 'Needs the status script',
          },
          spark: h.powerSeries,
          minSpan: 5,
        ),
      ]),
      const SizedBox(height: 6),
      Text('Charts cover the last 24 hours.', style: context.caption),
      if (s.disks.isNotEmpty) ...[
        const SectionLabel('Storage'),
        GroupCard(children: [
          for (final d in s.disks) _DiskRow(d, level(d.fraction * 100, 80, 92)),
        ]),
      ],
      if (h.drives.isNotEmpty) ...[
        const SectionLabel('Drive health'),
        GroupCard(children: [for (final d in h.drives) _DriveRow(d)]),
      ],
      const SectionLabel('Backup and remote access'),
      GroupCard(children: [
        _backupRow(context, h.backup),
        _remoteRow(context, h.remote),
      ]),
      if (h.drives.isEmpty && s.powerW == null) ...[
        const SizedBox(height: 12),
        Card(
          child: ListTile(
            leading: IconBadge(Icons.build_outlined, color: colors.info),
            title: const Text('Turn on drive health and power'),
            subtitle: const Text(
                'On the server, run: sudo ./infra/host/install.sh'),
          ),
        ),
      ],
      if (s.battery != null) ...[
        const SectionLabel('Battery'),
        _Battery(s.battery!),
      ],
    ]);
  }

  Widget _backupRow(BuildContext context, BackupStatus? b) {
    final colors = context.colors;
    final now = DateTime.now();
    final last = b?.lastRun ?? b?.fileAt;
    final (String title, String pill, Color color) = b == null
        ? ('Database backup', 'Unknown', colors.muted)
        : b.result != null && b.result != 'success'
            ? ('Last backup failed', 'Failed', colors.danger)
            : last == null
                ? (
                    'No backup has run yet',
                    b.scheduled == true ? 'Scheduled' : 'Not set up',
                    colors.warning
                  )
                : now.difference(last) > const Duration(hours: 36)
                    ? ('Backup is overdue', 'Overdue', colors.warning)
                    : ('Database backed up', 'OK', colors.success);
    return ListTile(
      leading: IconBadge(Icons.backup_outlined, color: color),
      title: Text(title),
      subtitle: Text([
        if (last != null) 'Last ${agoLabel(last, now)}',
        if (b?.fileBytes != null) formatBytes(b!.fileBytes!),
        if (b?.nextRun != null) 'next ${formatDate(b!.nextRun)}',
        if (b == null) 'No status from the server yet',
      ].join(' · ')),
      trailing: StatusPill(label: pill, color: color),
    );
  }

  Widget _remoteRow(BuildContext context, RemoteAccess? r) {
    final colors = context.colors;
    final (String pill, Color color) = r?.online == true
        ? ('Online', colors.success)
        : r?.state == null
            ? (r?.tailnetUrl == null ? 'Home only' : 'Set up', colors.muted)
            : r!.online == false
                ? ('Offline', colors.danger)
                : ('Off', colors.warning);
    final address = r?.dnsName ?? r?.tailnetUrl?.replaceFirst('https://', '');
    return ListTile(
      leading: IconBadge(Icons.public_outlined, color: color),
      title: const Text('Remote access'),
      subtitle: Text([
        if (address != null) address,
        if (r?.lanUrl != null) r!.lanUrl!,
        '${r?.pairedDevices ?? 0} paired device${r?.pairedDevices == 1 ? '' : 's'}',
      ].join(' · ')),
      trailing: StatusPill(label: pill, color: color),
    );
  }
}

class _DiskRow extends StatelessWidget {
  final DiskInfo d;
  final Color color;
  const _DiskRow(this.d, this.color);

  @override
  Widget build(BuildContext context) {
    final free = d.totalBytes - d.usedBytes;
    // The system drive opens the System tab, which shows what fills it.
    final tabs = d.mount == '/' ? DefaultTabController.maybeOf(context) : null;
    final row = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Expanded(
              child: Text(d.title,
                  style: const TextStyle(fontWeight: FontWeight.w600))),
          Text('${(d.fraction * 100).toStringAsFixed(0)}% used',
              style: context.caption),
          if (tabs != null)
            Icon(Icons.chevron_right, size: 18, color: context.colors.muted),
        ]),
        const SizedBox(height: 2),
        Text(
          [
            '${formatBytes(d.usedBytes)} of ${formatBytes(d.totalBytes)}',
            '${formatBytes(free < 0 ? 0 : free)} free',
            if (d.kind != null) d.mount,
          ].join(' · '),
          style: context.caption,
        ),
        const SizedBox(height: 10),
        LinearProgressIndicator(value: d.fraction, color: color),
      ]),
    );
    return tabs == null ? row : InkWell(onTap: () => tabs.animateTo(1), child: row);
  }
}

class _DriveRow extends StatelessWidget {
  final DriveHealth d;
  const _DriveRow(this.d);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (String label, Color color) = switch (d.health) {
      'ok' => ('Healthy', colors.success),
      'warning' => ('Watch', colors.warning),
      'failing' => ('Failing', colors.danger),
      _ => ('Unknown', colors.muted),
    };
    return ListTile(
      leading: IconBadge(Icons.storage_outlined, color: color),
      title: Text(d.model ?? d.device),
      subtitle: Text([
        d.device,
        if (d.sizeBytes != null) formatBytes(d.sizeBytes!),
        if (d.tempC != null) '${d.tempC!.toStringAsFixed(0)}°C',
        if (d.powerOnHours != null) '${(d.powerOnHours! / 24).round()} days powered on',
        if ((d.reallocated ?? 0) > 0) '${d.reallocated} bad sectors replaced',
        if ((d.pending ?? 0) > 0) '${d.pending} unreadable sectors',
      ].join(' · ')),
      trailing: StatusPill(label: label, color: color),
    );
  }
}

/// One reading. All tiles in a row share a height, so the chart sits at the
/// bottom of each whether or not there is a line of detail above it.
class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  final String? sub;
  final List<double> spark;
  final double minSpan;
  const _Stat(this.label, this.value, this.color,
      {this.sub, this.spark = const [], this.minSpan = 0});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(label, style: context.caption),
          const SizedBox(height: 4),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(value,
                style: TextStyle(
                    fontSize: 28,
                    height: 1.2,
                    fontWeight: FontWeight.w700,
                    color: color,
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          Text(sub ?? ' ',
              style: context.caption,
              maxLines: 2,
              overflow: TextOverflow.ellipsis),
          const Spacer(),
          const SizedBox(height: 10),
          SizedBox(
            height: 32,
            width: double.infinity,
            child: CustomPaint(
                painter: SparkPainter(spark, color, minSpan: minSpan)),
          ),
        ]),
      ),
    );
  }
}

class _Battery extends StatelessWidget {
  final BatteryInfo b;
  const _Battery(this.b);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final health = b.healthPct;
    final hc = health == null
        ? colors.muted
        : health < 60
            ? colors.danger
            : health < 80
                ? colors.warning
                : colors.success;
    return GroupCard(children: [
      ListTile(
        leading: IconBadge(Icons.battery_charging_full_outlined, color: colors.info),
        title: Text('Charge ${b.capacityPct ?? '—'}%'),
        subtitle: Text([
          if (b.status.isNotEmpty) b.status,
          if (b.powerW != null && b.powerW! > 0) '${b.powerW!.toStringAsFixed(1)} W',
        ].join(' · ')),
      ),
      ListTile(
        key: const ValueKey('battery-health'),
        leading: IconBadge(Icons.health_and_safety_outlined, color: hc),
        title: Text(health == null ? 'Health unknown' : 'Health ${health.toStringAsFixed(0)}%'),
        subtitle: Text([
          if (b.energyFullWh != null && b.energyDesignWh != null)
            '${b.energyFullWh!.toStringAsFixed(1)} of ${b.energyDesignWh!.toStringAsFixed(1)} Wh design capacity',
          if (b.cycles != null) '${b.cycles} cycles',
        ].join(' · ')),
      ),
    ]);
  }
}
