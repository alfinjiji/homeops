import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_system.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';
import 'terminal_screen.dart';

enum _Section { processes, services, scheduled }

/// Server → Tasks (admin): what is running, what failed and what is scheduled.
/// Look only: nothing here changes the server.
class TasksView extends StatefulWidget {
  final ApiClient api;
  const TasksView({super.key, required this.api});

  @override
  State<TasksView> createState() => _TasksViewState();
}

class _TasksViewState extends State<TasksView> {
  _Section _section = _Section.processes;
  bool _byMemory = false;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<TasksInfo>(
      load: widget.api.getTasks,
      interval: const Duration(seconds: 10),
      builder: _page,
    );
  }

  Widget _page(BuildContext context, TasksInfo info, LiveState live) {
    if (!info.supported) return const ServerTooOld();
    final now = DateTime.now();
    final stale = (info.installed && isStale(info.updatedAt)) || live.error != null;
    final failed = info.services.where((s) => s.failed).length;
    return PageList(children: [
      PageHeader(
        title: 'Tasks',
        subtitle: live.error != null
            ? 'Connection lost · last update ${agoLabel(live.updatedAt, now)}'
            : stale
                ? 'Last update ${agoLabel(info.updatedAt!, now)}'
                : 'Live',
        actions: [
          if (stale) StatusPill(label: 'Stale', color: context.colors.warning),
          OutlinedButton.icon(
            onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(
                fullscreenDialog: true, builder: (_) => TerminalScreen(api: widget.api))),
            icon: const Icon(Icons.terminal, size: 18),
            label: const Text('Terminal'),
          ),
          IconButton.outlined(
            onPressed: live.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      if (info.outdated) const NoticeBanner(outdatedMessage),
      if (failed > 0) NoticeBanner(failed == 1 ? '1 unit failed' : '$failed units failed'),
      const SizedBox(height: 14),
      SegmentedButton<_Section>(
        showSelectedIcon: false,
        segments: const [
          ButtonSegment(value: _Section.processes, label: Text('Processes')),
          ButtonSegment(value: _Section.services, label: Text('Services')),
          ButtonSegment(value: _Section.scheduled, label: Text('Scheduled')),
        ],
        selected: {_section},
        onSelectionChanged: (s) => setState(() => _section = s.first),
      ),
      const SizedBox(height: 12),
      ...switch (_section) {
        _Section.processes => _processes(context, info),
        _Section.services => info.installed ? _services(context, info) : _missing(),
        _Section.scheduled => info.installed ? _scheduled(context, info) : _missing(),
      },
    ]);
  }

  List<Widget> _missing() => const [
        _Note('Server scripts are not installed',
            'Services and scheduled jobs need the server script.', installCommand),
      ];

  List<Widget> _processes(BuildContext context, TasksInfo info) {
    final list = info.processes;
    if (list == null) {
      return const [
        _Note('The health agent is off', 'Processes come from the health agent.',
            'docker compose --profile health up -d'),
      ];
    }
    final sorted = [...list]..sort((a, b) =>
        _byMemory ? b.rssBytes.compareTo(a.rssBytes) : b.cpuPct.compareTo(a.cpuPct));
    return [
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text('Sort by', style: context.caption),
          for (final (label, memory) in const [('CPU', false), ('Memory', true)])
            ChoiceChip(
              label: Text(label),
              selected: _byMemory == memory,
              onSelected: (_) => setState(() => _byMemory = memory),
            ),
        ],
      ),
      const SizedBox(height: 8),
      GroupCard(children: [
        for (final p in sorted)
          ListTile(
            dense: true,
            title: Text(p.name),
            subtitle: Text(p.user, style: context.caption),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                    width: 52,
                    child: Text('${p.cpuPct.toStringAsFixed(1)}%', textAlign: TextAlign.right)),
                SizedBox(
                    width: 76,
                    child: Text(formatBytes(p.rssBytes), textAlign: TextAlign.right)),
              ],
            ),
          ),
      ]),
    ];
  }

  List<Widget> _services(BuildContext context, TasksInfo info) {
    final query = _search.text.trim().toLowerCase();
    final shown = info.services
        .where((s) =>
            query.isEmpty ||
            s.name.toLowerCase().contains(query) ||
            s.description.toLowerCase().contains(query))
        .toList()
      ..sort((a, b) {
        if (a.failed != b.failed) return a.failed ? -1 : 1;
        final running = (b.sub == 'running' ? 1 : 0) - (a.sub == 'running' ? 1 : 0);
        return running != 0 ? running : a.name.compareTo(b.name);
      });
    return [
      TextField(
        controller: _search,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(
            hintText: 'Search services', prefixIcon: Icon(Icons.search)),
      ),
      const SizedBox(height: 12),
      if (shown.isEmpty)
        Text('No service matches.', style: context.caption)
      else
        GroupCard(children: [
          for (final s in shown)
            ListTile(
              dense: true,
              leading: Icon(Icons.circle,
                  size: 10,
                  color: s.failed
                      ? context.colors.danger
                      : s.state == 'active'
                          ? context.colors.success
                          : context.colors.muted),
              title: Text(_bare(s.name)),
              subtitle: Text(s.description, style: context.caption),
              trailing: s.failed
                  ? StatusPill(label: 'Failed', color: context.colors.danger)
                  : Text(_capital(s.sub), style: context.caption),
              onTap: s.failed ? () => _showLog(context, s) : null,
            ),
        ]),
    ];
  }

  void _showLog(BuildContext context, SystemService s) {
    showAppModal<void>(
      context,
      (ctx) => ModalBody(
        title: s.name,
        subtitle: s.description,
        children: [
          if (s.log.isEmpty)
            const Text('No log lines were recorded.')
          else
            SelectableText(s.log.join('\n'),
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12, height: 1.5)),
          const SizedBox(height: 16),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  List<Widget> _scheduled(BuildContext context, TasksInfo info) {
    final now = DateTime.now();
    return [
      if (info.timers.isNotEmpty)
        GroupCard(children: [
          for (final t in info.timers)
            ListTile(
              dense: true,
              leading: Icon(
                  t.failed ? Icons.error_outline : Icons.schedule,
                  color: t.failed ? context.colors.danger : context.colors.muted),
              title: Text(_bare(t.unit.isEmpty ? t.name : t.unit)),
              subtitle: Text(
                [
                  if (t.lastRun == null)
                    'Not run yet'
                  else
                    '${t.failed ? 'Failed' : 'OK'} ${_when(t.lastRun!, now)}',
                  if (t.nextRun != null) 'next ${_when(t.nextRun!, now)}',
                ].join(' · '),
                style: context.caption,
              ),
            ),
        ]),
      if (info.cron.isNotEmpty) ...[
        const SectionLabel('Cron jobs'),
        GroupCard(children: [
          for (final c in info.cron)
            ListTile(
              dense: true,
              title: Text(c.program),
              subtitle: Text('${c.schedule} · ${c.user}', style: context.caption),
            ),
        ]),
      ],
      if (info.timers.isEmpty && info.cron.isEmpty)
        Text('Nothing is scheduled.', style: context.caption),
    ];
  }
}

/// "nginx.service" → "nginx"; other unit types keep their suffix.
String _bare(String unit) =>
    unit.endsWith('.service') ? unit.substring(0, unit.length - 8) : unit;

String _capital(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);

/// "today 2:30 AM", "tomorrow 2:30 AM", "12 Nov 2:30 AM".
String _when(DateTime t, DateTime now) {
  final days = DateTime.utc(t.year, t.month, t.day)
      .difference(DateTime.utc(now.year, now.month, now.day))
      .inDays;
  final day = switch (days) {
    0 => 'today',
    1 => 'tomorrow',
    -1 => 'yesterday',
    _ => formatShortDate(t),
  };
  return '$day ${formatTime(t)}';
}

/// Why a section is empty and the command that fills it.
class _Note extends StatelessWidget {
  final String title, message, command;
  const _Note(this.title, this.message, this.command);

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(message, style: context.caption),
            const SizedBox(height: 12),
            CommandBox(command),
          ],
        ),
      ),
    );
  }
}
