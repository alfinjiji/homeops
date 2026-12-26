import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../src/app_updater.dart';
import '../src/theme.dart';
import '../src/update_check.dart';

/// Banner shown when a newer release exists. Used on the login screen
/// (logged out) and in the main shell after login. [onUpdateNow] tapping
/// "Update now" opens the full download → verify → install → restart flow
/// on supported platforms; elsewhere it opens the release page.
class UpdateBanner extends StatelessWidget {
  final UpdateInfo info;
  final String? currentVersion;
  final VoidCallback onDismiss;
  final AppUpdater? updater;

  const UpdateBanner({
    super.key,
    required this.info,
    this.currentVersion,
    required this.onDismiss,
    this.updater,
  });

  @override
  Widget build(BuildContext context) {
    final asset = info.assetForCurrentPlatform();
    final scheme = Theme.of(context).colorScheme;
    final ink = scheme.onPrimaryContainer;
    final action = TextButton(
      style: TextButton.styleFrom(foregroundColor: ink),
      onPressed: asset != null
          ? () => showUpdateFlow(context, info, updater: updater)
          : () => launchUrl(
              Uri.parse(info.htmlUrl),
              mode: LaunchMode.externalApplication,
            ),
      child: Text(asset != null ? 'Update now' : 'View release'),
    );
    final message = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'HomeOps ${info.tag} is available',
          style: TextStyle(fontWeight: FontWeight.w600, color: ink),
        ),
        Text(
          currentVersion == null
              ? 'A newer version was found on GitHub.'
              : 'You have $currentVersion. Update to ${info.latestVersion}?',
          style: TextStyle(fontSize: 13, color: ink),
        ),
      ],
    );
    return Material(
      color: scheme.primaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
        child: LayoutBuilder(
          builder: (context, constraints) {
            // On phones the action moves under the text instead of
            // squeezing it into a narrow column.
            final stacked = constraints.maxWidth < 480;
            return Row(
              children: [
                Icon(Icons.system_update_outlined, color: ink),
                const SizedBox(width: 12),
                Expanded(
                  child: stacked
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [message, action],
                        )
                      : message,
                ),
                if (!stacked) action,
                IconButton(
                  icon: Icon(Icons.close, color: ink),
                  tooltip: 'Dismiss',
                  onPressed: onDismiss,
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Opens the update flow dialog (confirm → download → verify → install →
/// restart on Linux; download → verify → system installer on Android).
Future<void> showUpdateFlow(
  BuildContext context,
  UpdateInfo info, {
  AppUpdater? updater,
}) {
  return showDialog<void>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _UpdateFlowDialog(info: info, updater: updater),
  );
}

enum _Phase { confirm, downloading, verifying, installing, done, error }

class _UpdateFlowDialog extends StatefulWidget {
  final UpdateInfo info;
  final AppUpdater? updater;
  const _UpdateFlowDialog({required this.info, this.updater});

  @override
  State<_UpdateFlowDialog> createState() => _UpdateFlowDialogState();
}

class _UpdateFlowDialogState extends State<_UpdateFlowDialog> {
  late final AppUpdater _updater = widget.updater ?? AppUpdater();
  _Phase _phase = _Phase.confirm;
  double? _fraction;
  int _received = 0;
  final List<String> _log = [];
  String? _error;
  String? _manualCommand;
  bool _installerOpened = false;

  ReleaseAsset? get _asset => widget.info.assetForCurrentPlatform();

  String _mb(int bytes) => '${(bytes / 1048576).toStringAsFixed(1)} MB';

  @override
  void dispose() {
    _updater.cancel();
    super.dispose();
  }

  Future<void> _start() async {
    final asset = _asset;
    if (asset == null) {
      setState(() {
        _phase = _Phase.error;
        _error = 'No downloadable installer for this platform in this release.';
      });
      return;
    }
    setState(() {
      _phase = _Phase.downloading;
      _fraction = null;
      _received = 0;
      _error = null;
      _manualCommand = null;
      _log.clear();
    });
    try {
      final file = await _updater.downloadAsset(
        asset,
        onProgress: (fraction, received) {
          if (!mounted) return;
          setState(() {
            _fraction = fraction;
            _received = received;
          });
        },
      );
      if (!mounted) return;
      setState(() => _phase = _Phase.verifying);
      final sums = widget.info.sha256SumsAsset;
      final expected = sums == null
          ? null
          : await _updater.expectedSha256(sums.downloadUrl, asset.name);
      if (expected == null) {
        throw const AppUpdaterException(
          'The download could not be verified (no checksum available). Nothing was installed.',
        );
      }
      await _updater.verifySha256(file, expected);
      if (!mounted) return;
      if (Platform.isLinux) {
        setState(() => _phase = _Phase.installing);
        await _updater.installLinuxDeb(
          file,
          onLog: (line) {
            if (!mounted) return;
            setState(() {
              _log.add(line);
              if (_log.length > 40) _log.removeAt(0);
            });
          },
        );
        if (!mounted) return;
        setState(() => _phase = _Phase.done);
        await Future<void>.delayed(const Duration(milliseconds: 700));
        if (!mounted) return;
        await _updater.restartApp(); // relaunches the new binary, then exits
      } else if (Platform.isAndroid) {
        setState(() => _phase = _Phase.done);
        final opened = await _updater.openAndroidInstaller(file);
        if (mounted) setState(() => _installerOpened = opened);
      } else {
        setState(() {
          _phase = _Phase.error;
          _error = 'Automatic updates are only supported on Linux and Android.';
        });
      }
    } on AppUpdaterException catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = e.message;
        _manualCommand = e.manualCommand;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _phase = _Phase.error;
        _error = 'Update failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Update to ${widget.info.tag}?'),
      content: SizedBox(width: 420, child: _buildBody()),
      actions: _buildActions(),
    );
  }

  Widget _buildBody() {
    switch (_phase) {
      case _Phase.confirm:
        final asset = _asset;
        final body = widget.info.body?.trim() ?? '';
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              asset == null
                  ? 'No downloadable installer for this platform in this release. You can view the release page instead.'
                  : 'Download ${asset.name} (${_mb(asset.sizeBytes)}) and install the update.\nYour session and household data are preserved.',
            ),
            if (body.isNotEmpty) ...[
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(
                  child: SelectableText(body, style: context.caption),
                ),
              ),
            ],
          ],
        );
      case _Phase.downloading:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              _fraction == null
                  ? 'Downloading… ${_mb(_received)} received'
                  : 'Downloading… ${(_fraction! * 100).toStringAsFixed(0)}% (${_mb(_received)})',
            ),
            const SizedBox(height: 12),
            LinearProgressIndicator(value: _fraction),
          ],
        );
      case _Phase.verifying:
        return const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Verifying download checksum…'),
            SizedBox(height: 12),
            LinearProgressIndicator(value: null),
          ],
        );
      case _Phase.installing:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Installing… approve the system password prompt if one appears.',
            ),
            const SizedBox(height: 12),
            const LinearProgressIndicator(value: null),
            if (_log.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                height: 110,
                padding: const EdgeInsets.all(8),
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                child: SingleChildScrollView(
                  child: Text(
                    _log.join('\n'),
                    style: const TextStyle(
                      fontSize: 11,
                      fontFamily: 'monospace',
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      case _Phase.done:
        if (Platform.isAndroid) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                _installerOpened
                    ? 'The system installer was opened. Finish installing there, then reopen HomeOps — Android doesn’t let apps restart themselves across an install.'
                    : 'Download complete and verified. Opening the system installer…',
              ),
              if (_installerOpened) ...[
                const SizedBox(height: 10),
                Text(
                  'If Android says “App not installed” or the update conflicts with the existing app, '
                  'the installed copy was signed with a different key (older builds were). '
                  'Uninstall HomeOps once and install this APK again — your data is on the server. '
                  'Updates after that work in place.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
            ],
          );
        }
        return const Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Update installed. Restarting HomeOps into the new version…'),
            SizedBox(height: 12),
            LinearProgressIndicator(value: null),
          ],
        );
      case _Phase.error:
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.error_outline, color: context.colors.danger),
                const SizedBox(width: 8),
                Expanded(child: Text(_error ?? 'Update failed')),
              ],
            ),
            if (_manualCommand != null) ...[
              const SizedBox(height: 12),
              const Text('Or install manually:'),
              const SizedBox(height: 6),
              SelectableText(
                _manualCommand!,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
            ],
          ],
        );
    }
  }

  List<Widget> _buildActions() {
    switch (_phase) {
      case _Phase.confirm:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Later'),
          ),
          FilledButton(onPressed: _start, child: const Text('Update now')),
        ];
      case _Phase.downloading:
        return [
          TextButton(
            onPressed: () => _updater.cancel(),
            child: const Text('Cancel download'),
          ),
        ];
      case _Phase.verifying:
      case _Phase.installing:
        return const [];
      case _Phase.done:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Done'),
          ),
        ];
      case _Phase.error:
        return [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
          FilledButton(
            onPressed: () => setState(() => _phase = _Phase.confirm),
            child: const Text('Retry'),
          ),
        ];
    }
  }
}
