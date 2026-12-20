import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/sync/local_media.dart';
import '../src/sync/sync_controller.dart';
import '../src/sync/sync_models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Backup settings and status. Automatic backup runs on the home network;
/// the internet option and "Free up space" are opt-in.
class SyncScreen extends StatefulWidget {
  final ApiClient api;
  final SyncController sync;

  /// Test hook: replaces the platform folder picker.
  final Future<String?> Function()? pickFolder;
  const SyncScreen({super.key, required this.api, required this.sync, this.pickFolder});

  @override
  State<SyncScreen> createState() => _SyncScreenState();
}

class _SyncScreenState extends State<SyncScreen> {
  bool? _defaultPrivate;

  SyncController get c => widget.sync;

  @override
  void initState() {
    super.initState();
    c.start(auto: false);
    c.refreshPending();
    widget.api.getMediaDefaultPrivate().then((v) {
      if (mounted) setState(() => _defaultPrivate = v);
    }).catchError((_) {});
  }

  Future<void> _add() async {
    String? path;
    if (widget.pickFolder != null) {
      path = await widget.pickFolder!();
    } else {
      final uri = await FilePicker.pickDirectory();
      path = uri?.toFilePath();
    }
    if (path == null || !mounted) return;
    await c.addFolder(path);
  }

  Future<void> _clear() async {
    final snack = ScaffoldMessenger.of(context);
    List<LocalMedia> items;
    try {
      items = await c.reclaimable();
    } catch (e) {
      snack.showSnackBar(SnackBar(content: Text('Could not check the server. ${friendlyError(e)}')));
      return;
    }
    if (!mounted) return;
    if (items.isEmpty) {
      snack.showSnackBar(const SnackBar(content: Text('Nothing to clear — no backed-up files are on this device.')));
      return;
    }
    final total = items.fold<int>(0, (a, m) => a + m.size);
    final ok = await confirmDialog(
      context,
      title: 'Clear ${items.length} backed-up files?',
      message:
          'Removes ${formatBytes(total)} from this device. Each file is checked against your home server first; only files confirmed safe there are deleted.',
      actionLabel: 'Clear from this device',
    );
    if (!ok || !mounted) return;
    final n = await c.freeUp(items);
    snack.showSnackBar(SnackBar(content: Text('Cleared $n files from this device')));
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) {
        final s = c.settings;
        final colors = context.colors;
        final p = c.progress;
        return PageList(children: [
          PageHeader(
            title: 'Sync',
            subtitle: 'Back up photos and videos from this device to your home server.',
            actions: [
              if (c.phase == SyncPhase.syncing)
                OutlinedButton(onPressed: c.pause, child: const Text('Pause'))
              else if (c.phase == SyncPhase.paused)
                OutlinedButton(onPressed: c.resume, child: const Text('Resume')),
            ],
          ),
          const SizedBox(height: 14),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  StatusPill(
                    label: switch (c.route) {
                      SyncRoute.lan => 'Home network',
                      SyncRoute.tunnel => 'Over the internet',
                      SyncRoute.none => 'Not connected',
                    },
                    color: c.route == SyncRoute.none ? colors.warning : colors.success,
                  ),
                  const SizedBox(width: 8),
                  Expanded(child: Text(c.message, key: const ValueKey('sync-message'), style: context.caption)),
                ]),
                if (p != null) ...[
                  const SizedBox(height: 12),
                  LinearProgressIndicator(value: p.total == 0 ? null : (p.done + p.currentFraction) / p.total),
                  const SizedBox(height: 6),
                  Text('${p.done} of ${p.total} · ${p.current ?? ''}', style: context.caption),
                ] else if (c.pendingCount > 0)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text('${c.pendingCount} waiting to back up', style: context.caption),
                  ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  key: const ValueKey('sync-now'),
                  onPressed: c.running ? null : () => c.syncNow(manual: true),
                  icon: const Icon(Icons.sync, size: 18),
                  label: const Text('Sync now'),
                ),
              ]),
            ),
          ),
          const SectionLabel('Folders'),
          GroupCard(children: [
            if (s.folders.isEmpty)
              const ListTile(title: Text('No folders yet'), subtitle: Text('Add the folders whose photos and videos should be backed up.')),
            for (final f in s.folders)
              SwitchListTile(
                key: ValueKey('folder-$f'),
                value: !s.disabled.contains(f),
                onChanged: (v) => c.setFolderEnabled(f, v),
                title: Text(DirectoryMediaSource.folderName(f)),
                subtitle: Text(f, style: context.caption, overflow: TextOverflow.ellipsis),
                secondary: IconButton(
                  tooltip: 'Remove folder',
                  icon: const Icon(Icons.close),
                  onPressed: () => c.removeFolder(f),
                ),
              ),
            ListTile(
              key: const ValueKey('add-folder'),
              leading: const Icon(Icons.add),
              title: const Text('Add folder'),
              onTap: _add,
            ),
          ]),
          const SectionLabel('When to back up'),
          GroupCard(children: [
            SwitchListTile(
              key: const ValueKey('auto-home'),
              value: s.autoOnHome,
              onChanged: (v) => c.update(s.copyWith(autoOnHome: v)),
              title: const Text('Automatically on home network'),
              subtitle: Text('Starts when your home server is reachable.', style: context.caption),
            ),
            SwitchListTile(
              key: const ValueKey('over-internet'),
              value: s.overInternet,
              onChanged: (v) => c.update(s.copyWith(overInternet: v)),
              title: const Text('Also over the internet'),
              subtitle: Text('Uses the built-in private tunnel when you are away. Off by default.', style: context.caption),
            ),
            if (s.overInternet) ...[
              SwitchListTile(
                value: s.allowMobileData,
                onChanged: (v) => c.update(s.copyWith(allowMobileData: v)),
                title: const Text('Allow mobile data'),
                subtitle: Text('Daily limit ${s.dailyMobileCapMb} MB', style: context.caption),
              ),
              SwitchListTile(
                value: s.onlyWhileCharging,
                onChanged: (v) => c.update(s.copyWith(onlyWhileCharging: v)),
                title: const Text('Only while charging'),
              ),
            ],
          ]),
          const SectionLabel('Privacy'),
          GroupCard(children: [
            SwitchListTile(
              key: const ValueKey('default-private'),
              value: _defaultPrivate ?? false,
              onChanged: _defaultPrivate == null
                  ? null
                  : (v) async {
                      setState(() => _defaultPrivate = v);
                      try {
                        await widget.api.setMediaDefaultPrivate(v);
                      } catch (_) {
                        if (mounted) setState(() => _defaultPrivate = !v);
                      }
                    },
              title: const Text('New uploads are private'),
              subtitle: Text('Private items are visible only to you — not even admins. Everything else is shared with the household.', style: context.caption),
            ),
          ]),
          const SectionLabel('Storage on this device'),
          GroupCard(children: [
            SwitchListTile(
              key: const ValueKey('free-up'),
              value: s.freeUpSpace,
              onChanged: (v) => c.update(s.copyWith(freeUpSpace: v)),
              title: const Text('Free up space after backup'),
              subtitle: Text('Deletes originals from this device once the server confirms them. Off by default.', style: context.caption),
            ),
            ListTile(
              key: const ValueKey('clear-backed-up'),
              leading: Icon(Icons.cleaning_services_outlined, color: colors.danger),
              title: const Text('Clear backed-up media'),
              subtitle: Text('Manually remove files already safe on the server.', style: context.caption),
              onTap: _clear,
            ),
          ]),
        ]);
      },
    );
  }
}

