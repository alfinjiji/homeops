import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/theme.dart';
import '../src/widgets.dart';

/// Pieces shared by the System, Tasks and Terminal pages.

const installCommand = 'sudo ./infra/host/install.sh';
const upgradeCommand = 'git pull && docker compose up -d --build';

/// A command to run on the server, with a copy button.
class CommandBox extends StatelessWidget {
  final String command;
  const CommandBox(this.command, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(kControlRadius),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 10),
              child: SelectableText(command,
                  style: const TextStyle(fontFamily: 'monospace', fontSize: 12.5, height: 1.5)),
            ),
          ),
          IconButton(
            tooltip: 'Copy',
            icon: const Icon(Icons.copy, size: 18),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: command));
              if (context.mounted) showSnack(context, 'Copied');
            },
          ),
        ],
      ),
    );
  }
}

/// A warning above the page content.
class NoticeBanner extends StatelessWidget {
  final String message;
  const NoticeBanner(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    final color = context.colors.warning;
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(kControlRadius),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_outlined, size: 20, color: color),
          const SizedBox(width: 10),
          Expanded(child: Text(message)),
        ],
      ),
    );
  }
}

/// What to show when the server cannot answer this page yet.
class ServerTooOld extends StatelessWidget {
  const ServerTooOld({super.key});

  @override
  Widget build(BuildContext context) => const EmptyState(
        icon: Icons.system_update_alt,
        title: 'Update the server',
        message: 'This server is older than the app. Run this in the infra folder on the server.',
        extra: CommandBox(upgradeCommand),
      );
}

class ScriptsMissing extends StatelessWidget {
  final String message;
  const ScriptsMissing(this.message, {super.key});

  @override
  Widget build(BuildContext context) => EmptyState(
        icon: Icons.build_outlined,
        title: 'Server scripts are not installed',
        message: message,
        extra: const CommandBox(installCommand),
      );
}

const outdatedMessage =
    'Server scripts are out of date. Run “$installCommand” on the server.';

/// The reports are written every minute; older than this means something stopped.
bool isStale(DateTime? updatedAt) =>
    updatedAt != null && DateTime.now().difference(updatedAt) > const Duration(minutes: 5);
