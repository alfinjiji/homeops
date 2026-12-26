import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_system.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';

/// Server → Updates (admins): is a newer HomeOps out, what is in it, and one
/// button that fetches, rebuilds and restarts the server with progress shown.
class UpdatesView extends StatelessWidget {
  final ApiClient api;
  const UpdatesView({super.key, required this.api});

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<UpdateInfo>(
      load: api.getServerUpdate,
      interval: const Duration(seconds: 20),
      builder: (context, info, live) {
        if (!info.supported) return const ServerTooOld();
        if (!info.installed) {
          return const ScriptsMissing(
              'Updating HomeOps from the app needs the update helper. Run the installer once; '
              'after that every update is one button.');
        }
        return _Updates(api, info, live);
      },
    );
  }
}

class _Updates extends StatefulWidget {
  final ApiClient api;
  final UpdateInfo info;
  final LiveState live;
  const _Updates(this.api, this.info, this.live);

  @override
  State<_Updates> createState() => _UpdatesState();
}

/// How long to wait for the helper to pick a request up.
const updateAnswerTimeout = Duration(minutes: 2);

class _UpdatesState extends State<_Updates> {
  Timer? _poll;

  /// The request just sent and when, until the helper's files show it.
  String? _pendingId;
  String? _pendingAction;
  DateTime? _pendingAt;
  bool _sending = false;
  String? _unanswered;

  UpdateInfo get info => widget.info;
  LiveState get live => widget.live;
  UpdateRun? get run => info.status;

  bool get _runInProgress => run?.running == true;

  /// A request sent but not yet visible in the helper's files.
  bool get _waiting {
    final at = _pendingAt;
    if (at == null) return false;
    if (_pendingAction == 'check') {
      final c = info.check?.checkedAt;
      return c == null || c.isBefore(at);
    }
    return run?.id != _pendingId;
  }

  bool get _busy => _sending || _runInProgress || (_waiting && _unanswered == null);

  @override
  void initState() {
    super.initState();
    _syncPolling();
  }

  @override
  void didUpdateWidget(_Updates old) {
    super.didUpdateWidget(old);
    final at = _pendingAt;
    if (at != null && !_waiting) {
      _pendingId = _pendingAction = _pendingAt = null;
    } else if (at != null &&
        DateTime.now().difference(at) > updateAnswerTimeout &&
        _unanswered == null) {
      _unanswered = 'The server did not answer. Run “$installCommand” on the server again.';
    }
    _syncPolling();
  }

  /// While something runs, look again every few seconds instead of every 20.
  /// During a restart the server is briefly unreachable; that is expected.
  void _syncPolling() {
    final fast = _runInProgress || (_waiting && _unanswered == null);
    if (fast && _poll == null) {
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => live.refresh());
    } else if (!fast) {
      _poll?.cancel();
      _poll = null;
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    super.dispose();
  }

  Future<void> _send(String action) async {
    setState(() {
      _sending = true;
      _unanswered = null;
    });
    try {
      final id = await widget.api.requestServerUpdate(action);
      _pendingId = id;
      _pendingAction = action;
      _pendingAt = DateTime.now().toUtc().subtract(const Duration(seconds: 5));
      await live.refresh();
    } catch (e) {
      if (mounted) showSnack(context, friendlyError(e));
    } finally {
      if (mounted) setState(() => _sending = false);
      _syncPolling();
    }
  }

  Future<void> _confirmApply() async {
    final c = info.check;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(c?.latestVersion == null
            ? 'Update HomeOps?'
            : 'Update to ${_version(c!.latestVersion)}?'),
        content: DialogBody(
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('The server downloads the new version, rebuilds HomeOps and restarts it.'),
                const SizedBox(height: 10),
                _Bullet(Icons.timelapse, 'On a small server the rebuild can take several minutes.'),
                _Bullet(Icons.wifi_off, 'The app disconnects for a minute while HomeOps restarts. That is normal.'),
                _Bullet(Icons.undo, 'If the new version does not start, the server goes back to the old one by itself.'),
                _Bullet(Icons.shield_outlined, 'Your data and Docker volumes are not touched.'),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Update now')),
        ],
      ),
    );
    if (ok == true && mounted) await _send('apply');
  }

  Future<void> _confirmRollback() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Go back to the previous version?'),
        content: const DialogBody(
          child: Text('The server returns to the version it had before the last update, '
              'rebuilds it and restarts. Your data is not touched.'),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Go back')),
        ],
      ),
    );
    if (ok == true && mounted) await _send('rollback');
  }

  void _history() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Update history'),
        content: DialogBody(
          child: info.history.isEmpty
              ? const Text('Nothing has been updated from the app yet.')
              : SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final h in info.history)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 10),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(_runTitle(h), style: const TextStyle(fontWeight: FontWeight.w600)),
                              Text(
                                [
                                  if (h.startedAt != null) formatDate(h.startedAt),
                                  if (h.from != null && h.to != null) '${h.from} → ${h.to}',
                                  if (h.state == 'failed') (h.error ?? 'failed'),
                                  if (h.rolledBack) 'went back by itself',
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
          if (_canRollback)
            TextButton(
              onPressed: () {
                Navigator.pop(ctx);
                _confirmRollback();
              },
              child: const Text('Go back to the previous version'),
            ),
          FilledButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  bool get _canRollback =>
      !_busy &&
      info.history.any((h) => h.action == 'apply' && h.state == 'succeeded' && h.to != null);

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final c = info.check;
    final checking = (_waiting && _pendingAction == 'check' && _unanswered == null) || _sending;
    // A no-op ("already up to date") needs no progress card, just a short note;
    // a real run stays for an hour, a failure until the next run.
    final showRun = run != null &&
        !run!.upToDate &&
        (_runInProgress || _recent(run!) || run!.state == 'failed');
    final justUpToDate = run != null &&
        run!.upToDate &&
        run!.finishedAt != null &&
        now.difference(run!.finishedAt!) < const Duration(minutes: 10);
    return PageList(children: [
      PageHeader(
        title: 'Updates',
        subtitle: live.error != null
            ? (_runInProgress
                ? 'Reconnecting… HomeOps is restarting'
                : 'Connection lost · last update ${agoLabel(live.updatedAt, now)}')
            : c?.checkedAt != null
                ? 'Checked ${agoLabel(c!.checkedAt!, now)}'
                : 'Not checked yet',
        actions: [
          OutlinedButton.icon(
            onPressed: _busy ? null : () => _send('check'),
            icon: checking ? const BusyIndicator() : const Icon(Icons.search, size: 18),
            label: Text(checking ? 'Checking…' : 'Check now'),
          ),
          IconButton.outlined(
            onPressed: live.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      if (_unanswered != null) NoticeBanner(_unanswered!),
      const SectionLabel('HomeOps on this server'),
      _VersionCard(
        check: c,
        branch: info.branch,
        busy: _busy,
        onUpdate: _confirmApply,
      ),
      if (c != null && c.error != null) NoticeBanner('Could not check: ${c.error}'),
      if (c != null && c.available && c.localChanges.isNotEmpty)
        NoticeBanner('This server’s HomeOps folder has local changes, so it cannot update by itself: '
            '${c.localChanges.join(', ')}.'),
      if (c != null && c.available && c.diverged)
        const NoticeBanner('This server has commits that are not upstream, so it cannot update '
            'by itself.'),
      if (justUpToDate)
        _Note(Icons.check_circle, context.colors.success,
            'You’re already on the latest version — nothing was changed.'),
      if (showRun) ...[
        const SectionLabel('Progress'),
        _RunCard(run!),
      ],
      if (c != null && c.available && c.commits.isNotEmpty) ...[
        SectionLabel('What’s new · ${c.behind} ${c.behind == 1 ? 'change' : 'changes'}'),
        GroupCard(children: [
          for (final k in c.commits)
            ListTile(
              dense: true,
              title: Text(k.subject),
              subtitle: Text(
                [k.sha, if (k.date != null) formatDate(k.date)].join(' · '),
                style: context.caption,
              ),
            ),
        ]),
      ],
      const SizedBox(height: 8),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          onPressed: _history,
          icon: const Icon(Icons.history, size: 18),
          label: const Text('History'),
        ),
      ),
    ]);
  }

  /// A finished run stays on screen for an hour, then the page is quiet again.
  bool _recent(UpdateRun r) =>
      r.finishedAt != null && DateTime.now().difference(r.finishedAt!) < const Duration(hours: 1);
}

String _version(String? v) => v == null ? '' : 'v${v.split('+').first}';

String _runTitle(UpdateRun r) {
  final what = switch (r.action) {
    'apply' => 'Update',
    'rollback' => 'Go back',
    _ => 'Check',
  };
  return switch (r.state) {
    'succeeded' => '$what · done',
    'failed' => '$what · failed',
    _ => '$what · running',
  };
}

class _Note extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String text;
  const _Note(this.icon, this.color, this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Row(
          children: [
            Icon(icon, size: 18, color: color),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: context.caption)),
          ],
        ),
      );
}

class _Bullet extends StatelessWidget {
  final IconData icon;
  final String text;
  const _Bullet(this.icon, this.text);

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 18, color: context.colors.muted),
            const SizedBox(width: 10),
            Expanded(child: Text(text, style: context.caption)),
          ],
        ),
      );
}

class _VersionCard extends StatelessWidget {
  final UpdateCheck? check;
  final String? branch;
  final bool busy;
  final VoidCallback onUpdate;
  const _VersionCard({
    required this.check,
    required this.branch,
    required this.busy,
    required this.onUpdate,
  });

  @override
  Widget build(BuildContext context) {
    final c = check;
    final colors = context.colors;
    final blocked = c != null && (c.localChanges.isNotEmpty || c.diverged);
    final (label, color) = c == null
        ? ('Not checked', colors.muted)
        : c.error != null
            ? ('Check failed', colors.danger)
            : c.available
                ? ('Update available', colors.warning)
                : ('Up to date', colors.success);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        c?.currentVersion == null ? 'Unknown version' : _version(c!.currentVersion),
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        [
                          'Running now',
                          if (c?.currentSha != null) c!.currentSha!,
                          if (branch != null) 'branch $branch',
                        ].join(' · '),
                        style: context.caption,
                      ),
                    ],
                  ),
                ),
                StatusPill(label: label, color: color),
              ],
            ),
            if (c != null && c.available) ...[
              const Divider(height: 28),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          c.latestVersion == null ? 'A newer version' : _version(c.latestVersion),
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                        Text(
                          'Available · ${c.behind} ${c.behind == 1 ? 'change' : 'changes'}',
                          style: context.caption,
                        ),
                      ],
                    ),
                  ),
                  FilledButton.icon(
                    onPressed: busy || blocked ? null : onUpdate,
                    icon: busy
                        ? const BusyIndicator()
                        : const Icon(Icons.system_update_alt, size: 18),
                    label: Text(busy ? 'Working…' : 'Update now'),
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _RunCard extends StatelessWidget {
  final UpdateRun run;
  const _RunCard(this.run);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final title = switch ((run.state, run.action)) {
      ('running', 'rollback') => 'Going back…',
      ('running', _) => 'Updating…',
      ('succeeded', _) when run.note != null => run.note!,
      ('succeeded', 'rollback') => 'Back on the previous version',
      ('succeeded', _) => 'Updated',
      _ => run.rolledBack ? 'Update failed — went back' : 'Failed',
    };
    final color = switch (run.state) {
      'running' => colors.warning,
      'succeeded' => colors.success,
      _ => colors.danger,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                    child: Text(title,
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600))),
                StatusPill(
                  label: switch (run.state) {
                    'running' => 'Running',
                    'succeeded' => 'Done',
                    _ => 'Failed',
                  },
                  color: color,
                ),
              ],
            ),
            if (run.running)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Safe to leave this page. The app reconnects by itself when HomeOps is back.',
                  style: context.caption,
                ),
              ),
            const SizedBox(height: 12),
            for (final s in run.steps) _StepRow(s),
            if (run.state == 'failed' && run.error != null) ...[
              const SizedBox(height: 8),
              Text(run.error!, style: TextStyle(fontSize: 13, color: colors.danger)),
              if (run.note != null) ...[
                const SizedBox(height: 4),
                Text(run.note!, style: context.caption),
              ],
            ],
          ],
        ),
      ),
    );
  }
}

class _StepRow extends StatelessWidget {
  final UpdateStep step;
  const _StepRow(this.step);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final Widget icon = switch (step.state) {
      'done' => Icon(Icons.check_circle, size: 20, color: colors.success),
      'running' => const SizedBox(width: 20, height: 20, child: BusyIndicator()),
      'failed' => Icon(Icons.error, size: 20, color: colors.danger),
      'skipped' => Icon(Icons.remove_circle_outline, size: 20, color: colors.muted),
      _ => Icon(Icons.radio_button_unchecked, size: 20, color: colors.muted),
    };
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 24, height: 24, child: Center(child: icon)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  step.label,
                  style: TextStyle(
                    color: step.state == 'pending' || step.state == 'skipped' ? colors.muted : null,
                    fontWeight: step.state == 'running' ? FontWeight.w600 : null,
                  ),
                ),
                if (step.state == 'skipped')
                  Text('Not run', style: context.caption),
                if (step.detail != null && step.state != 'done')
                  Text(step.detail!, style: context.caption),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
