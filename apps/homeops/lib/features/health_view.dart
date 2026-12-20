import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Live host health: CPU, memory, temperature, load, battery and disks.
class HealthView extends StatefulWidget {
  final ApiClient api;
  const HealthView({super.key, required this.api});

  @override
  State<HealthView> createState() => _HealthViewState();
}

class _HealthViewState extends State<HealthView> {
  late Future<HostHealth> _future = widget.api.getHostHealth();
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(seconds: 30), (_) => _reload());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _reload() {
    if (mounted) setState(() => _future = widget.api.getHostHealth());
  }

  @override
  Widget build(BuildContext context) {
    return AsyncBody<HostHealth>(
      future: _future,
      isEmpty: (h) => h.latest == null,
      empty: const EmptyState(
        icon: Icons.monitor_heart_outlined,
        title: 'No health data yet',
        message: 'Start the host agent (docker compose --profile health up -d) and readings will appear within a minute.',
      ),
      onRetry: _reload,
      builder: (context, h) {
        final s = h.latest!;
        final colors = context.colors;
        Color level(double? v, double warn, double crit) =>
            v == null ? colors.muted : v >= crit ? colors.danger : v >= warn ? colors.warning : colors.success;
        return PageList(children: [
          PageHeader(
            title: h.hostName ?? 'Home server',
            subtitle: s.stale ? 'Last reading ${formatDate(s.ts.toLocal())} — the agent is not reporting' : 'Live · updates every 30 s',
            actions: [IconButton.outlined(onPressed: _reload, tooltip: 'Refresh', icon: const Icon(Icons.refresh))],
          ),
          const SizedBox(height: 14),
          Wrap(spacing: 12, runSpacing: 12, children: [
            _Stat('CPU', s.cpuPct == null ? '—' : '${s.cpuPct!.toStringAsFixed(0)}%', level(s.cpuPct, 70, 90), spark: h.cpuSeries),
            _Stat(
              'Memory',
              s.memPct == null ? '—' : '${s.memPct!.toStringAsFixed(0)}%',
              level(s.memPct, 80, 92),
              sub: s.memUsedBytes == null ? null : '${formatBytes(s.memUsedBytes!)} of ${formatBytes(s.memTotalBytes ?? 0)}',
            ),
            _Stat('Temperature', s.tempC == null ? '—' : '${s.tempC!.toStringAsFixed(0)}°C', level(s.tempC, 70, 85)),
            _Stat(
              'Load',
              s.load1 == null ? '—' : s.load1!.toStringAsFixed(2),
              colors.info,
              sub: s.load5 == null ? null : '5m ${s.load5!.toStringAsFixed(2)} · 15m ${s.load15?.toStringAsFixed(2) ?? '—'}',
              spark: h.loadSeries,
            ),
          ]),
          if (s.battery != null) ...[
            const SectionLabel('Battery'),
            _Battery(s.battery!),
          ],
          if (s.disks.isNotEmpty) ...[
            const SectionLabel('Disks'),
            GroupCard(children: [
              for (final d in s.disks)
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Row(children: [
                      Expanded(child: Text(d.mount, style: const TextStyle(fontWeight: FontWeight.w600))),
                      Text('${formatBytes(d.usedBytes)} / ${formatBytes(d.totalBytes)}', style: context.caption),
                    ]),
                    const SizedBox(height: 8),
                    LinearProgressIndicator(value: d.fraction, color: level(d.fraction * 100, 80, 92)),
                  ]),
                ),
            ]),
          ],
        ]);
      },
    );
  }
}

class _Stat extends StatelessWidget {
  final String label, value;
  final Color color;
  final String? sub;
  final List<double>? spark;
  const _Stat(this.label, this.value, this.color, {this.sub, this.spark});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 220,
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: context.caption),
            const SizedBox(height: 4),
            Text(value, style: TextStyle(fontSize: 28, fontWeight: FontWeight.w700, color: color)),
            if (sub != null) Text(sub!, style: context.caption),
            if (spark != null && spark!.length > 1) ...[
              const SizedBox(height: 8),
              SizedBox(height: 32, width: double.infinity, child: CustomPaint(painter: SparkPainter(spark!, color))),
            ],
          ]),
        ),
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
    final hc = health == null ? colors.muted : health < 60 ? colors.danger : health < 80 ? colors.warning : colors.success;
    return GroupCard(children: [
      ListTile(
        leading: IconBadge(Icons.battery_charging_full_outlined, color: colors.info),
        title: Text('Charge ${b.capacityPct ?? '—'}%'),
        subtitle: Text([
          if (b.status.isNotEmpty) b.status,
          if (b.powerW != null) '${b.powerW!.toStringAsFixed(1)} W',
        ].join(' · '), style: context.caption),
      ),
      ListTile(
        key: const ValueKey('battery-health'),
        leading: IconBadge(Icons.health_and_safety_outlined, color: hc),
        title: Text(health == null ? 'Health unknown' : 'Health ${health.toStringAsFixed(0)}%'),
        subtitle: Text([
          if (b.energyFullWh != null && b.energyDesignWh != null)
            '${b.energyFullWh!.toStringAsFixed(1)} of ${b.energyDesignWh!.toStringAsFixed(1)} Wh design capacity',
          if (b.cycles != null) '${b.cycles} cycles',
        ].join(' · '), style: context.caption),
      ),
    ]);
  }
}

class SparkPainter extends CustomPainter {
  final List<double> values;
  final Color color;
  SparkPainter(this.values, this.color);

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    final lo = values.reduce((a, b) => a < b ? a : b);
    final hi = values.reduce((a, b) => a > b ? a : b);
    final span = (hi - lo) == 0 ? 1.0 : hi - lo;
    final path = Path();
    for (var i = 0; i < values.length; i++) {
      final x = size.width * i / (values.length - 1);
      final y = size.height - (values[i] - lo) / span * size.height;
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    canvas.drawPath(path, Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2);
  }

  @override
  bool shouldRepaint(SparkPainter old) => old.values != values || old.color != color;
}
