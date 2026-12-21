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
        return _System(info, live);
      },
    );
  }
}

class _System extends StatelessWidget {
  final SystemInfo info;
  final LiveState live;
  const _System(this.info, this.live);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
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
        GroupCard(children: [for (final c in info.cleanup) _CleanupRow(c)]),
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
  const _CleanupRow(this.option);

  @override
  Widget build(BuildContext context) {
    final (name, note) = cleanupText[option.id] ?? (option.id, '');
    return ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      title: Text(name),
      subtitle: Text(note, style: context.caption),
      trailing: Text(formatBytes(option.bytes), style: context.caption),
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
