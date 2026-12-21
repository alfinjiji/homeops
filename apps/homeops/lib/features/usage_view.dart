import 'package:intl/intl.dart' hide TextDirection;
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/charts.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Month-wise usage of the server (power, network, storage) and any custom
/// metric. The bars are billing cycles; the current one shows a projection to
/// the end of the cycle. House utility bills live under Utilities.
class UsageView extends StatefulWidget {
  final ApiClient api;
  const UsageView({super.key, required this.api});

  @override
  State<UsageView> createState() => _UsageViewState();
}

typedef _UsageData = ({List<UsageMetric> metrics, UsageSeries? series});

class _UsageViewState extends State<UsageView> {
  String? _selected;
  String? _loaded;

  bool get _admin => widget.api.userRole == 'admin';

  Future<_UsageData> _load() async {
    // Money spent on bills is shown under Bills and Utilities.
    final metrics = (await widget.api.getUsageMetrics())
        .where((m) => m.source != 'bills')
        .toList();
    if (metrics.isEmpty) return (metrics: metrics, series: null);
    final current = metrics.firstWhere((m) => m.id == _selected,
        orElse: () => metrics.first);
    _selected = current.id;
    final series = await widget.api.getUsageSeries(current.id);
    _loaded = current.id;
    return (metrics: metrics, series: series);
  }

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<_UsageData>(
      load: _load,
      interval: const Duration(seconds: 30),
      builder: (context, data, live) {
        final metrics = data.metrics;
        final series = data.series;
        if (series == null) {
          return const EmptyState(
            icon: Icons.bolt_outlined,
            title: 'No metrics',
            message: 'Add a metric to start tracking usage.',
          );
        }
        return PageList(children: [
          PageHeader(
            title: 'Usage',
            subtitle: 'Month by month, on your own billing cycle.',
            actions: [
              if (_admin)
                OutlinedButton.icon(
                  key: const ValueKey('add-metric'),
                  onPressed: () => _addMetric(context, live.refresh),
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
                selected: m.id == _selected,
                onSelected: (_) {
                  setState(() => _selected = m.id);
                  live.refresh();
                },
              ),
          ]),
          const SizedBox(height: 12),
          if (_loaded != _selected)
            const Padding(
                padding: EdgeInsets.all(32),
                child: Center(child: BusyIndicator()))
          else
            _Detail(
              series: series,
              admin: _admin,
              api: widget.api,
              onChanged: live.refresh,
            ),
        ]);
      },
    );
  }

  Future<void> _addMetric(
      BuildContext context, Future<void> Function() refresh) async {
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
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                TextField(controller: name, decoration: const InputDecoration(labelText: 'Name (e.g. Generator fuel)')),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  isExpanded: true,
                  initialValue: kind,
                  decoration: const InputDecoration(labelText: 'Source'),
                  items: const [
                    DropdownMenuItem(value: 'manual', child: Text('Meter readings you type in')),
                    DropdownMenuItem(value: 'shelly', child: Text('Shelly smart plug (kWh)')),
                    DropdownMenuItem(value: 'tasmota', child: Text('Tasmota smart plug (kWh)')),
                  ],
                  onChanged: (v) => set(() => kind = v ?? 'manual'),
                ),
                const SizedBox(height: 12),
                if (kind == 'manual')
                  TextField(controller: unit, decoration: const InputDecoration(labelText: 'Unit (e.g. m³)'))
                else
                  TextField(controller: url, decoration: const InputDecoration(labelText: 'Plug address (http://192.168.1.50)')),
              ]),
            ),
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
      await refresh();
    } catch (e) {
      if (context.mounted) showSnack(context, friendlyError(e));
    }
  }
}

class _Detail extends StatelessWidget {
  final UsageSeries series;
  final bool admin;
  final ApiClient api;
  final Future<void> Function() onChanged;
  const _Detail({required this.series, required this.admin, required this.api, required this.onChanged});

  /// What to do when a metric has nothing to show yet.
  String _setup(UsageMetric m) => switch (m.source) {
        'server_power' => 'No readings yet. Run “sudo ./infra/host/install.sh” on the server, or add a smart plug under Customize.',
        'net_counters' => 'No readings yet. Start the host agent: docker compose --profile health up -d.',
        _ => 'Not configured yet — connect a source to see data.',
      };

  @override
  Widget build(BuildContext context) {
    final m = series.metric;
    final cur = series.current;
    final colors = context.colors;
    final delta = cur.deltaPct;
    final month = DateFormat.MMM();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('This cycle', style: context.caption),
            Text(formatAmount(cur.value, m.unit), key: const ValueKey('usage-current'), style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Wrap(spacing: 8, runSpacing: 6, children: [
              StatusPill(label: 'Projected ${formatAmount(cur.projected, m.unit)}', color: cur.overThreshold ? colors.danger : colors.info),
              if (delta != null)
                StatusPill(label: '${delta >= 0 ? '+' : ''}${delta.toStringAsFixed(0)}% vs last', color: delta > 15 ? colors.warning : colors.muted),
              if (cur.overThreshold) StatusPill(label: 'Over alert limit', color: colors.danger),
            ]),
            const SizedBox(height: 8),
            Text(m.sourceLabel, style: context.caption),
            if (!m.configured) ...[
              const SizedBox(height: 4),
              Text(_setup(m), style: TextStyle(color: colors.warning)),
            ],
          ]),
        ),
      ),
      const SizedBox(height: 12),
      Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: BarChart(
            key: const ValueKey('usage-chart'),
            limit: m.alertThreshold,
            format: (v) => formatAmount(v, m.unit),
            bars: [
              for (final p in series.periods)
                Bar(month.format(p.start), p.value,
                    ghost: p.current && cur.projected > p.value ? cur.projected : null,
                    faded: p.estimated),
            ],
          ),
        ),
      ),
      if (admin) ...[
        const SizedBox(height: 12),
        Wrap(spacing: 8, runSpacing: 8, children: [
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
      await onChanged();
    } catch (e) {
      if (context.mounted) showSnack(context, friendlyError(e));
    }
  }

  Future<void> _customize(BuildContext context) async {
    final m = series.metric;
    var cycle = m.cycleDay;
    var months = m.historyMonths;
    var plugKind = m.plugKind ?? 'shelly';
    final plugUrl = TextEditingController(text: m.plugUrl ?? '');
    final limit = TextEditingController(text: m.alertThreshold?.toString() ?? '');
    final hasPlug = m.source == 'plug' || m.source == 'server_power';
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, set) => AlertDialog(
          title: Text('Customize ${m.name}'),
          content: DialogBody(
            child: SingleChildScrollView(
              padding: const EdgeInsets.only(top: 6),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                DropdownButtonFormField<int>(
                  initialValue: cycle,
                  decoration: const InputDecoration(labelText: 'Billing cycle starts on day'),
                  items: [for (var d = 1; d <= 28; d++) DropdownMenuItem(value: d, child: Text('$d'))],
                  onChanged: (v) => set(() => cycle = v ?? 1),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<int>(
                  initialValue: months,
                  decoration: const InputDecoration(labelText: 'History'),
                  items: const [
                    DropdownMenuItem(value: 6, child: Text('6 months')),
                    DropdownMenuItem(value: 12, child: Text('12 months')),
                  ],
                  onChanged: (v) => set(() => months = v ?? 6),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: limit,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: InputDecoration(labelText: 'Alert above (${m.unit}, optional)'),
                ),
                if (hasPlug) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: plugKind,
                    decoration: const InputDecoration(labelText: 'Smart plug type'),
                    items: const [
                      DropdownMenuItem(value: 'shelly', child: Text('Shelly')),
                      DropdownMenuItem(value: 'tasmota', child: Text('Tasmota')),
                    ],
                    onChanged: (v) => set(() => plugKind = v ?? 'shelly'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: plugUrl,
                    decoration: InputDecoration(
                      labelText: 'Plug address (optional)',
                      helperText: m.source == 'server_power'
                          ? 'Replaces the processor sensor and its history'
                          : null,
                    ),
                  ),
                ],
              ]),
            ),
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
        final url = plugUrl.text.trim();
        final plugChanged = hasPlug && url.isNotEmpty && (url != m.plugUrl || plugKind != m.plugKind);
        await api.patchUsageMetric(m.id, {
          'cycle_day': cycle,
          'history_months': months,
          'alert_threshold': double.tryParse(limit.text.trim()),
          if (plugChanged) 'plug_kind': plugKind,
          if (plugChanged) 'plug_url': url,
        });
        await onChanged();
      } else if (action == 'delete') {
        await api.deleteUsageMetric(m.id);
        await onChanged();
      }
    } catch (e) {
      if (context.mounted) showSnack(context, friendlyError(e));
    }
  }
}
