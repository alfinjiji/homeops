import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

String formatAmount(double v, String unit) {
  final s = v >= 100 ? v.toStringAsFixed(0) : v >= 10 ? v.toStringAsFixed(1) : v.toStringAsFixed(2);
  return '$s $unit';
}

/// Month-wise usage for electricity, internet, storage, bills and any custom
/// metric. The chart bars are billing cycles; the current one shows a
/// projection to the end of the cycle.
class UsageView extends StatefulWidget {
  final ApiClient api;
  const UsageView({super.key, required this.api});

  @override
  State<UsageView> createState() => _UsageViewState();
}

class _UsageViewState extends State<UsageView> {
  late Future<List<UsageMetric>> _metrics = widget.api.getUsageMetrics();
  String? _selected;
  Future<UsageSeries>? _series;

  bool get _admin => widget.api.userRole == 'admin';

  void _reload() => setState(() {
        _metrics = widget.api.getUsageMetrics();
        _series = null;
      });

  void _select(UsageMetric m) => setState(() {
        _selected = m.id;
        _series = widget.api.getUsageSeries(m.id);
      });

  @override
  Widget build(BuildContext context) {
    return AsyncBody<List<UsageMetric>>(
      future: _metrics,
      isEmpty: (m) => m.isEmpty,
      empty: const EmptyState(icon: Icons.bolt_outlined, title: 'No metrics', message: 'Add a metric to start tracking usage.'),
      onRetry: _reload,
      builder: (context, metrics) {
        final current = metrics.firstWhere((m) => m.id == _selected, orElse: () => metrics.first);
        _series ??= widget.api.getUsageSeries(current.id);
        _selected = current.id;
        return PageList(children: [
          PageHeader(
            title: 'Usage',
            subtitle: 'Month by month, on your own billing cycle.',
            actions: [
              if (_admin)
                OutlinedButton.icon(
                  key: const ValueKey('add-metric'),
                  onPressed: () => _addMetric(context),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add metric'),
                ),
            ],
          ),
          const SizedBox(height: 12),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final m in metrics)
              ChoiceChip(
                key: ValueKey('metric-${m.key}'),
                label: Text(m.name),
                selected: m.id == current.id,
                onSelected: (_) => _select(m),
              ),
          ]),
          const SizedBox(height: 12),
          FutureBuilder<UsageSeries>(
            future: _series,
            builder: (context, snap) {
              if (snap.connectionState != ConnectionState.done) return const Padding(padding: EdgeInsets.all(32), child: Center(child: BusyIndicator()));
              if (snap.hasError) return ErrorState(message: friendlyError(snap.error), onRetry: _reload);
              return _Detail(
                series: snap.data!,
                admin: _admin,
                api: widget.api,
                onChanged: _reload,
              );
            },
          ),
        ]);
      },
    );
  }

  Future<void> _addMetric(BuildContext context) async {
    final name = TextEditingController();
    final unit = TextEditingController();
    final url = TextEditingController();
    var kind = 'manual';
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: const Text('Add metric'),
          content: DialogBody(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (e.g. Water)')),
              const SizedBox(height: 8),
              TextField(controller: unit, decoration: const InputDecoration(labelText: 'Unit (e.g. m³)')),
              const SizedBox(height: 8),
              DropdownButtonFormField<String>(
                initialValue: kind,
                decoration: const InputDecoration(labelText: 'Source'),
                items: const [
                  DropdownMenuItem(value: 'manual', child: Text('Manual readings')),
                  DropdownMenuItem(value: 'shelly', child: Text('Shelly plug (kWh)')),
                  DropdownMenuItem(value: 'tasmota', child: Text('Tasmota plug (kWh)')),
                ],
                onChanged: (v) => set(() => kind = v ?? 'manual'),
              ),
              if (kind != 'manual') ...[
                const SizedBox(height: 8),
                TextField(controller: url, decoration: const InputDecoration(labelText: 'Plug address (http://192.168.1.50)')),
              ],
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Add')),
          ],
        ),
      ),
    );
    if (ok != true) return;
    try {
      await widget.api.createUsageMetric(
        name: name.text.trim(),
        unit: kind == 'manual' ? unit.text.trim() : 'kWh',
        source: kind == 'manual' ? 'manual' : 'plug',
        plugKind: kind == 'manual' ? null : kind,
        plugUrl: kind == 'manual' ? null : url.text.trim(),
      );
      _reload();
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }
}

class _Detail extends StatelessWidget {
  final UsageSeries series;
  final bool admin;
  final ApiClient api;
  final VoidCallback onChanged;
  const _Detail({required this.series, required this.admin, required this.api, required this.onChanged});

  @override
  Widget build(BuildContext context) {
    final m = series.metric;
    final cur = series.current;
    final colors = context.colors;
    final delta = cur.deltaPct;
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This cycle', style: context.caption),
            Text(formatAmount(cur.value, m.unit), key: const ValueKey('usage-current'), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, children: [
              StatusPill(label: 'Projected ${formatAmount(cur.projected, m.unit)}', color: cur.overThreshold ? colors.danger : colors.info),
              if (delta != null)
                StatusPill(label: '${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(0)}% vs last', color: delta > 15 ? colors.warning : colors.muted),
              if (cur.overThreshold) StatusPill(label: 'Over alert limit', color: colors.danger),
            ]),
            const SizedBox(height: 4),
            Text(m.sourceLabel, style: context.caption),
            if (!m.configured) Text('Not configured yet — connect a source to see data.', style: TextStyle(color: colors.warning)),
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: SizedBox(
            height: 180,
            child: CustomPaint(
              key: const ValueKey('usage-chart'),
              size: Size.infinite,
              painter: UsageChartPainter(
                series.periods,
                projected: cur.projected,
                threshold: m.alertThreshold,
                bar: kLink,
                muted: colors.muted,
                danger: colors.danger,
                label: DateFormat.MMM(),
              ),
            ),
          ),
        ),
      ),
      if (admin) ...[
        const SizedBox(height: 12),
        Wrap(spacing: 8, children: [
          OutlinedButton.icon(
            key: const ValueKey('customize-metric'),
            onPressed: () => _customize(context),
            icon: const Icon(Icons.tune, size: 18),
            label: const Text('Customize'),
          ),
          if (m.source == 'manual')
            OutlinedButton.icon(
              key: const ValueKey('add-reading'),
              onPressed: () => _reading(context),
              icon: const Icon(Icons.edit_note, size: 18),
              label: const Text('Add reading'),
            ),
        ]),
      ],
    ]);
  }

  Future<void> _reading(BuildContext context) async {
    final v = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Add ${series.metric.name} reading'),
        content: DialogBody(
          child: TextField(
            controller: v,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: 'Meter value today (${series.metric.unit})'),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
        ],
      ),
    );
    final value = double.tryParse(v.text.trim());
    if (ok != true || value == null) return;
    try {
      await api.addUsageReading(series.metric.id, DateTime.now(), value);
      onChanged();
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  Future<void> _customize(BuildContext context) async {
    final m = series.metric;
    var cycle = m.cycleDay;
    var months = m.historyMonths;
    final limit = TextEditingController(text: m.alertThreshold?.toString() ?? '');
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text('Customize ${m.name}'),
          content: DialogBody(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              DropdownButtonFormField<int>(
                initialValue: cycle,
                decoration: const InputDecoration(labelText: 'Billing cycle starts on day'),
                items: [for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text('$d'))],
                onChanged: (v) => set(() => cycle = v ?? 1),
              ),
              const SizedBox(height: 8),
              DropdownButtonFormField<int>(
                initialValue: months,
                decoration: const InputDecoration(labelText: 'History'),
                items: const [
                  DropdownMenuItem(value: 6, child: Text('6 months')),
                  DropdownMenuItem(value: 12, child: Text('12 months')),
                ],
                onChanged: (v) => set(() => months = v ?? 6),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: limit,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: InputDecoration(labelText: 'Alert above (${m.unit}, optional)'),
              ),
            ]),
          ),
          actions: [
            if (!m.isDefault)
              TextButton(
                style: TextButton.styleFrom(foregroundColor: Theme.of(ctx).colorScheme.error),
                onPressed: () => Navigator.pop(ctx, 'delete'),
                child: const Text('Delete metric'),
              ),
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(ctx, 'save'), child: const Text('Save')),
          ],
        ),
      ),
    );
    try {
      if (action == 'save') {
        final t = double.tryParse(limit.text.trim());
        await api.patchUsageMetric(m.id, {'cycle_day': cycle, 'history_months': months, 'alert_threshold': t});
        onChanged();
      } else if (action == 'delete') {
        await api.deleteUsageMetric(m.id);
        onChanged();
      }
    } catch (e) {
      if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }
}

/// Bars per billing cycle; the current cycle is drawn as a solid bar plus a
/// lighter projection to the end of the cycle.
class UsageChartPainter extends CustomPainter {
  final List<UsagePeriod> periods;
  final double projected;
  final double? threshold;
  final Color bar, muted, danger;
  final DateFormat label;

  UsageChartPainter(this.periods, {required this.projected, this.threshold, required this.bar, required this.muted, required this.danger, required this.label});

  @override
  void paint(Canvas canvas, Size size) {
    if (periods.isEmpty) return;
    const bottom = 22.0;
    final h = size.height - bottom;
    var top = projected;
    for (final p in periods) {
      if (p.value > top) top = p.value;
    }
    if (threshold != null && threshold! > top) top = threshold!;
    if (top <= 0) top = 1;
    final slot = size.width / periods.length;
    final w = slot * 0.6;
    for (var i = 0; i < periods.length; i++) {
      final p = periods[i];
      final x = slot * i + (slot - w) / 2;
      final vh = p.value / top * h;
      if (p.current && projected > p.value) {
        final ph = projected / top * h;
        canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h - ph, w, ph), const Radius.circular(4)), Paint()..color = bar.withValues(alpha: 0.25));
      }
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, h - vh, w, vh), const Radius.circular(4)), Paint()..color = p.estimated ? bar.withValues(alpha: 0.6) : bar);
      final tp = TextPainter(
        text: TextSpan(text: label.format(p.start), style: TextStyle(fontSize: 11, color: muted)),
        textDirection: TextDirection.ltr,
      )..layout();
      tp.paint(canvas, Offset(slot * i + (slot - tp.width) / 2, h + 6));
    }
    if (threshold != null) {
      final y = h - threshold! / top * h;
      canvas.drawLine(Offset(0, y), Offset(size.width, y), Paint()..color = danger..strokeWidth = 1);
    }
  }

  @override
  bool shouldRepaint(UsageChartPainter o) => o.periods != periods || o.projected != projected || o.threshold != threshold;
}
