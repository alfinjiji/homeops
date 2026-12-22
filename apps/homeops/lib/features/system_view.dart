import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_system.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';

const _categoryNames = {
  'swap': 'Swap file',
  'docker': 'Docker',
  'system': 'System files',
  'snaps': 'Snaps',
  'logs': 'Logs',
  'package_cache': 'Package cache',
  'home': 'Home folders',
  'other': 'Other',
};

// Validated for colour-blind separation; the legend carries names and sizes,
// so colour is never the only cue.
const _categoryLight = {
  'swap': Color(0xFF257DE0),
  'docker': Color(0xFFF47230),
  'system': Color(0xFF00B894),
  'snaps': Color(0xFFF2A600),
  'logs': Color(0xFFEE7FAC),
  'package_cache': Color(0xFF008A17),
  'home': Color(0xFF7B5BD6),
  'other': Color(0xFF9AA1AB),
};
const _categoryDark = {
  'swap': Color(0xFF338CED),
  'docker': Color(0xFFE76624),
  'system': Color(0xFF00A888),
  'snaps': Color(0xFFD28E05),
  'logs': Color(0xFFE24D8B),
  'package_cache': Color(0xFF0AAC23),
  'home': Color(0xFF8F71EE),
  'other': Color(0xFF6B727D),
};

/// What each cleanup is called and what it costs you.
const cleanupText = {
  'docker_leftovers': ('Docker leftovers', 'The next server rebuild is slower.'),
  'packages': ('Package cache and old kernels', 'The running kernel is never removed.'),
  'logs': ('System logs', 'Older log history is gone.'),
  'old_snaps': (
    'Old snap versions',
    'You cannot roll back to them, and their saved data copy goes too.'
  ),
};

/// Server → System: what fills the system drive, what can be freed, and what
/// the machine is.
class SystemView extends StatelessWidget {
  final ApiClient api;
  const SystemView({super.key, required this.api});

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<SystemInfo>(
      load: api.getSystem,
      interval: const Duration(seconds: 15),
      builder: (context, info, live) {
        if (!info.supported) return const ServerTooOld();
        if (!info.installed) {
          return const ScriptsMissing(
              'Specs, the drive breakdown and cleanup need a small script on the server.');
        }
        return _System(api, info, live);
      },
    );
  }
}

class _System extends StatefulWidget {
  final ApiClient api;
  final SystemInfo info;
  final LiveState live;
  const _System(this.api, this.info, this.live);

  @override
  State<_System> createState() => _SystemState();
}

class _SystemState extends State<_System> {
  /// Boxes the admin has ticked or cleared; the rest follow the defaults.
  final _chosen = <String, bool>{};
  bool _starting = false;
  Timer? _poll;

  SystemInfo get info => widget.info;
  LiveState get live => widget.live;
  bool get _admin => widget.api.userRole == 'admin';

  bool _running(String action) => info.jobs.any((j) => j.running && j.action == action);
  CleanupJob? _latest(String action) {
    for (final j in info.jobs) {
      if (j.action == action) return j;
    }
    return null;
  }

  bool _selected(CleanupOption c) =>
      c.bytes > 0 && !_running(c.id) && (_chosen[c.id] ?? c.id != 'old_snaps');

  List<CleanupOption> get _picked => [for (final c in info.cleanup) if (_selected(c)) c];

  @override
  void initState() {
    super.initState();
    _syncPolling();
  }

  @override
  void didUpdateWidget(_System old) {
    super.didUpdateWidget(old);
    _syncPolling();
  }

  /// While something runs, look again every few seconds instead of every 15.
  void _syncPolling() {
    final running = info.jobs.any((j) => j.running);
    if (running && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => live.refresh());
    } else if (!running) {
      _poll?.cancel();
      _poll = null;
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _start(List<String> actions) async {
    setState(() => _starting = true);
    try {
      await widget.api.startCleanup(actions);
      await live.refresh();
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  Future<void> _confirm() async {
    final picked = _picked;
    final total = picked.fold<int>(0, (a, c) => a + c.bytes);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Clean up the system drive?'),
        content: DialogBody(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final c in picked) ...[
                  Text('${cleanupText[c.id]?.$1 ?? c.id} · ${formatBytes(c.bytes)}',
                      style: const TextStyle(fontWeight: FontWeight.w600)),
                  Text(cleanupText[c.id]?.$2 ?? '', style: context.caption),
                  const SizedBox(height: 10),
                ],
                Text('Your files, app data and Docker volumes are not touched.',
                    style: context.caption),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text('Clean · ${formatBytes(total)}')),
        ],
      ),
    );
    if (ok == true && mounted) await _start([for (final c in picked) c.id]);
  }

  void _history() {
    final jobs = info.jobs.where((j) => !j.running).toList();
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Cleanup history'),
        content: DialogBody(
          child: jobs.isEmpty
              ? const Text('Nothing has been cleaned yet.')
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final j in jobs)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(cleanupText[j.action]?.$1 ?? j.action,
                                  style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(
                                [
                                  if (j.createdAt != null) formatDate(j.createdAt),
                                  if (j.actor != null) j.actor!,
                                  j.status == 'succeeded'
                                      ? 'freed ${formatBytes(j.freedBytes ?? 0)}'
                                      : 'failed${j.detail == null ? '' : ': ${j.detail}'}',
                                ].join(' · '),
                                style: context.caption,
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
        ),
        actions: [
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final scanning = _running('scan');
    final busy = _starting || info.jobs.any((j) => j.running);
    final drive = info.drive;
    final stale = isStale(info.updatedAt) || live.error != null;
    final driveColumn = [
      const SectionLabel('System drive'),
      if (drive == null)
        const Card(
          child: Padding(
            padding: EdgeInsets.all(18),
            child: Text('The first drive scan is still running. It can take a few minutes.'),
          ),
        )
      else
        _DriveCard(drive),
      if (info.cleanup.isNotEmpty) ...[
        const SectionLabel('Free up space'),
        Card(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final c in info.cleanup) ...[
                _CleanupRow(
                  c,
                  admin: _admin,
                  checked: _selected(c),
                  onChecked: busy ? null : (v) => setState(() => _chosen[c.id] = v),
                  running: _running(c.id),
                  latest: _latest(c.id),
                  onRetry: busy ? null : () => _start([c.id]),
                ),
                const Divider(),
              ],
              _CleanupFooter(
                admin: _admin,
                last: info.jobs.where((j) => j.status == 'succeeded').firstOrNull,
                picked: _picked.fold<int>(0, (a, c) => a + c.bytes),
                busy: busy,
                onClean: _picked.isEmpty || busy ? null : _confirm,
                onHistory: _history,
              ),
            ],
          ),
        ),
      ],
    ];
    final aboutColumn = [
      if (info.advice.isNotEmpty) ...[
        const SectionLabel('Worth fixing'),
        GroupCard(children: [for (final a in info.advice) _AdviceRow(a, info.specs)]),
      ],
      if (info.specs != null) ...[
        const SectionLabel('This server'),
        _SpecsCard(info.specs!),
      ],
    ];

    return PageList(children: [
      PageHeader(
        title: 'System',
        subtitle: [
          if (live.error != null)
            'Connection lost · last update ${agoLabel(live.updatedAt, now)}'
          else if (stale)
            'Last update ${agoLabel(info.updatedAt!, now)}'
          else if (drive?.scannedAt != null)
            'Drive scanned ${agoLabel(drive!.scannedAt!, now)}'
          else
            'Live',
        ].join(' · '),
        actions: [
          if (stale) StatusPill(label: 'Stale', color: context.colors.warning),
          if (_admin)
            OutlinedButton.icon(
              onPressed: busy ? null : () => _start(['scan']),
              icon: scanning ? const BusyIndicator() : const Icon(Icons.search, size: 18),
              label: Text(scanning ? 'Scanning…' : 'Scan now'),
            ),
          IconButton.outlined(
            onPressed: live.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      if (info.outdated) const NoticeBanner(outdatedMessage),
      LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 760) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [...driveColumn, ...aboutColumn]);
        }
        Widget column(List<Widget> children) => Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children));
        return Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [column(driveColumn), const SizedBox(width: 16), column(aboutColumn)],
        );
      }),
    ]);
  }
}

class _DriveCard extends StatelessWidget {
  final DriveUse drive;
  const _DriveCard(this.drive);

  @override
  Widget build(BuildContext context) {
    final palette =
        Theme.of(context).brightness == Brightness.dark ? _categoryDark : _categoryLight;
    Color colorOf(String key) => palette[key] ?? palette['other']!;
    final total = drive.totalBytes <= 0 ? 1 : drive.totalBytes;
    final categories = [...drive.categories]..sort((a, b) => b.bytes.compareTo(a.bytes));
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text.rich(TextSpan(children: [
              TextSpan(
                  text: formatBytes(drive.usedBytes),
                  style: const TextStyle(fontSize: 24, fontWeight: FontWeight.w700)),
              TextSpan(
                  text:
                      '  of ${formatBytes(drive.totalBytes)} used · ${formatBytes(drive.freeBytes)} free',
                  style: context.caption),
            ])),
            const SizedBox(height: 12),
            Semantics(
              label: 'Drive use by category, listed below',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Container(
                  height: 12,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  child: LayoutBuilder(
                    builder: (context, box) => Row(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final c in categories)
                          Container(
                            width: box.maxWidth * (c.bytes / total).clamp(0, 1),
                            // A gap of the surface colour keeps neighbours apart.
                            decoration: BoxDecoration(
                              color: colorOf(c.name),
                              border: Border(
                                  right: BorderSide(
                                      color: Theme.of(context).colorScheme.surface, width: 1)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 14),
            for (final c in categories)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(
                  children: [
                    Container(
                      width: 10,
                      height: 10,
                      decoration:
                          BoxDecoration(color: colorOf(c.name), shape: BoxShape.circle),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text(_categoryNames[c.name] ?? c.name)),
                    Text(formatBytes(c.bytes), style: context.caption),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _CleanupRow extends StatelessWidget {
  final CleanupOption option;
  final bool admin, checked, running;
  final ValueChanged<bool>? onChecked;
  final CleanupJob? latest;
  final VoidCallback? onRetry;
  const _CleanupRow(
    this.option, {
    required this.admin,
    required this.checked,
    required this.running,
    required this.onChecked,
    required this.latest,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    final (name, note) = cleanupText[option.id] ?? (option.id, '');
    final job = latest;
    final failed = job != null && job.status == 'failed';
    // A result stays for ten minutes, until the next scan has taken over.
    final freed = job != null &&
        job.status == 'succeeded' &&
        job.finishedAt != null &&
        DateTime.now().difference(job.finishedAt!) < const Duration(minutes: 10);
    return ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      leading: !admin
          ? null
          : running
              ? const SizedBox(width: 48, height: 48, child: Center(child: BusyIndicator()))
              : Checkbox(
                  value: checked,
                  semanticLabel: 'Select $name',
                  onChanged: option.bytes > 0 && onChecked != null
                      ? (v) => onChecked!(v ?? false)
                      : null,
                ),
      title: Text(name),
      subtitle: failed
          ? Text(job.detail ?? 'The cleanup failed.',
              style: TextStyle(fontSize: 13, color: context.colors.danger))
          : Text(note, style: context.caption),
      trailing: running
          ? Text('Cleaning…', style: context.caption)
          : failed && onRetry != null && admin
              ? TextButton(onPressed: onRetry, child: const Text('Retry'))
              : freed
                  ? StatusPill(
                      label: 'Freed ${formatBytes(job.freedBytes ?? 0)}',
                      color: context.colors.success)
                  : Text(formatBytes(option.bytes), style: context.caption),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (option.items.isEmpty) Text('Nothing to remove.', style: context.caption),
        for (final i in option.items)
          Text('${i.name} · ${formatBytes(i.bytes)}', style: context.caption),
      ],
    );
  }
}

class _CleanupFooter extends StatelessWidget {
  final bool admin, busy;
  final CleanupJob? last;
  final int picked;
  final VoidCallback? onClean;
  final VoidCallback onHistory;
  const _CleanupFooter({
    required this.admin,
    required this.busy,
    required this.last,
    required this.picked,
    required this.onClean,
    required this.onHistory,
  });

  @override
  Widget build(BuildContext context) {
    if (!admin) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text('Only an admin can clean up.', style: context.caption),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 14),
      child: Wrap(
        spacing: 12,
        runSpacing: 8,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  last?.finishedAt == null
                      ? 'No cleanup yet'
                      : 'Last cleanup ${agoLabel(last!.finishedAt!, DateTime.now())} · freed ${formatBytes(last!.freedBytes ?? 0)}',
                  style: context.caption,
                ),
              ),
              TextButton(onPressed: onHistory, child: const Text('History')),
            ],
          ),
          FilledButton.icon(
            onPressed: onClean,
            icon: busy ? const BusyIndicator() : const Icon(Icons.cleaning_services_outlined, size: 18),
            label: Text(busy
                ? 'Cleaning…'
                : picked > 0
                    ? 'Clean selected · ${formatBytes(picked)}'
                    : 'Nothing selected'),
          ),
        ],
      ),
    );
  }
}

const _growVolume = 'sudo vgs\n'
    'sudo lvextend -l +100%FREE -r "\$(findmnt -no SOURCE /)"';

const _shrinkSwap = 'sudo fallocate -l 4G /swap.new && sudo chmod 600 /swap.new '
    '&& sudo mkswap /swap.new && sudo swapon /swap.new\n'
    'sudo swapoff /swap.img\n'
    'sudo rm /swap.img && sudo fallocate -l 4G /swap.img && sudo chmod 600 /swap.img\n'
    'sudo mkswap /swap.img && sudo swapon /swap.img\n'
    'sudo swapoff /swap.new && sudo rm /swap.new';

/// Changes too risky for a button: the app explains and you run them.
class _AdviceRow extends StatelessWidget {
  final SizedItem advice;
  final ServerSpecs? specs;
  const _AdviceRow(this.advice, this.specs);

  @override
  Widget build(BuildContext context) {
    final size = formatBytes(advice.bytes);
    final memory = specs?.memoryBytes;
    final (title, detail, how, command) = switch (advice.name) {
      'unallocated' => (
          '$size of the drive is not in use',
          'The system volume is smaller than the drive.',
          'Back up first. Check the free space with the first command. This is hard to undo: '
              'the volume cannot be shrunk while in use.',
          _growVolume,
        ),
      'swap' => (
          'The swap file is larger than needed',
          memory == null
              ? '$size of swap.'
              : '$size of swap for ${formatBytes(memory)} of memory.',
          'Run one line at a time. A temporary swap file keeps memory safe meanwhile. '
              'Check the swap file’s name with “swapon --show”.',
          _shrinkSwap,
        ),
      _ => (advice.name, size, '', ''),
    };
    return ListTile(
      leading: IconBadge(Icons.build_outlined, color: context.colors.info),
      title: Text(title),
      subtitle: Text(detail, style: context.caption),
      trailing: command.isEmpty
          ? null
          : TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: const Text('How to fix'),
                  content: DialogBody(
                    child: SingleChildScrollView(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Text(how),
                          const SizedBox(height: 12),
                          CommandBox(command),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    FilledButton(
                        onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
                  ],
                ),
              ),
              child: const Text('How to fix'),
            ),
    );
  }
}

class _SpecsCard extends StatelessWidget {
  final ServerSpecs s;
  const _SpecsCard(this.s);

  @override
  Widget build(BuildContext context) {
    final rows = <(String, String?)>[
      ('Model', s.model),
      (
        'Processor',
        [?s.cpu, if (s.cores != null) '${s.cores} cores'].join(' · ')
      ),
      ('Memory', s.memoryBytes == null ? null : formatBytes(s.memoryBytes!)),
      ('Swap', s.swapBytes == null ? null : formatBytes(s.swapBytes!)),
      ('System', s.os),
      ('Kernel', s.kernel),
      ('Docker', s.dockerVersion),
      for (final d in s.drives)
        (
          'Drive ${d.name}',
          [?d.model, formatBytes(d.sizeBytes), d.type.toUpperCase()].join(' · ')
        ),
      ('Address', s.addresses.join(', ')),
      ('Up for', s.uptimeSeconds == null ? null : formatUptime(s.uptimeSeconds!)),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          children: [
            for (final (label, value) in rows)
              if (value != null && value.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(width: 92, child: Text(label, style: context.caption)),
                      Expanded(child: SelectableText(value)),
                    ],
                  ),
                ),
          ],
        ),
      ),
    );
  }
}
