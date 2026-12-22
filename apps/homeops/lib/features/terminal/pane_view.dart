import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:xterm/xterm.dart';

import '../../src/theme.dart';
import 'pane_session.dart';
import 'terminal_look.dart';
import 'workspace.dart';

/// Shortcuts the terminal view itself handles (copy, paste, select all). Ctrl+C
/// and Ctrl+V are left to the shell, as in Terminator.
Map<ShortcutActivator, Intent> terminalShortcuts(TargetPlatform platform) {
  final apple =
      platform == TargetPlatform.macOS || platform == TargetPlatform.iOS;
  return {
    SingleActivator(
      LogicalKeyboardKey.keyC,
      control: !apple,
      meta: apple,
      shift: !apple,
    ): CopySelectionTextIntent.copy,
    SingleActivator(
      LogicalKeyboardKey.keyV,
      control: !apple,
      meta: apple,
      shift: !apple,
    ): const PasteTextIntent(
      SelectionChangedCause.keyboard,
    ),
    SingleActivator(LogicalKeyboardKey.insert, shift: true):
        const PasteTextIntent(SelectionChangedCause.keyboard),
    SingleActivator(
      LogicalKeyboardKey.keyA,
      control: !apple,
      meta: apple,
      shift: !apple,
    ): const SelectAllTextIntent(
      SelectionChangedCause.keyboard,
    ),
  };
}

/// One shell on screen: the terminal, plus what to show while it connects,
/// when it fails, or after it ends.
class PaneView extends StatelessWidget {
  final TerminalWorkspace workspace;
  final PaneSession pane;

  /// Draw the focus border (only useful when there is more than one pane).
  final bool showFocus;
  final FocusOnKeyEventCallback onKey;
  final void Function(PaneSession pane, Offset globalPosition) onMenu;
  final VoidCallback onClose;

  const PaneView({
    super.key,
    required this.workspace,
    required this.pane,
    required this.showFocus,
    required this.onKey,
    required this.onMenu,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final theme = terminalTheme(brightness);
    final focused = identical(workspace.focused, pane);
    final scheme = Theme.of(context).colorScheme;
    return ListenableBuilder(
      listenable: Listenable.merge([pane, workspace]),
      builder: (context, _) => Listener(
        onPointerDown: (_) => workspace.focusPane(pane),
        child: DecoratedBox(
          decoration: BoxDecoration(color: theme.background),
          position: DecorationPosition.background,
          child: DecoratedBox(
            // In front of the terminal, so the border is not painted over.
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              border: showFocus
                  ? Border.all(
                      color: focused ? scheme.primary : Colors.transparent,
                      width: 1.5,
                    )
                  : null,
            ),
            child: Stack(
              children: [
                Positioned.fill(
                  child: TerminalView(
                    pane.terminal,
                    controller: pane.controller,
                    focusNode: pane.focus,
                    scrollController: pane.scroll,
                    autofocus: focused,
                    readOnly: !pane.live,
                    theme: theme,
                    textStyle: terminalStyle(workspace.fontSize),
                    padding: const EdgeInsets.all(8),
                    shortcuts: terminalShortcuts(Theme.of(context).platform),
                    onKeyEvent: onKey,
                    onSecondaryTapDown: (d, _) =>
                        onMenu(pane, d.globalPosition),
                  ),
                ),
                if (pane.state == PaneState.connecting)
                  Positioned.fill(
                    child: _Scrim(
                      theme: theme,
                      child: _Status(pane: pane, theme: theme),
                    ),
                  ),
                if (pane.state == PaneState.failed)
                  Positioned.fill(
                    child: _Scrim(
                      theme: theme,
                      child: _Status(
                        pane: pane,
                        theme: theme,
                        workspace: workspace,
                        onClose: onClose,
                      ),
                    ),
                  ),
                if (pane.state == PaneState.ended)
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: _EndedBar(
                      pane: pane,
                      workspace: workspace,
                      theme: theme,
                      onClose: onClose,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Scrim extends StatelessWidget {
  final TerminalTheme theme;
  final Widget child;
  const _Scrim({required this.theme, required this.child});
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: theme.background.withValues(alpha: 0.88),
    child: Center(child: child),
  );
}

class _Status extends StatelessWidget {
  final PaneSession pane;
  final TerminalTheme theme;
  final TerminalWorkspace? workspace;
  final VoidCallback? onClose;
  const _Status({
    required this.pane,
    required this.theme,
    this.workspace,
    this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    if (pane.state == PaneState.connecting) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              color: theme.foreground,
            ),
          ),
          const SizedBox(width: 12),
          Text('Connecting…', style: TextStyle(color: theme.foreground)),
        ],
      );
    }
    return Padding(
      padding: const EdgeInsets.all(20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 360),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, color: context.colors.danger, size: 28),
            const SizedBox(height: 8),
            Text(
              pane.message ?? 'The terminal could not open.',
              textAlign: TextAlign.center,
              style: TextStyle(color: theme.foreground),
            ),
            const SizedBox(height: 14),
            Wrap(
              spacing: 8,
              children: [
                FilledButton(
                  onPressed: () => workspace?.reconnect(pane),
                  child: const Text('Try again'),
                ),
                OutlinedButton(onPressed: onClose, child: const Text('Close')),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _EndedBar extends StatelessWidget {
  final PaneSession pane;
  final TerminalWorkspace workspace;
  final TerminalTheme theme;
  final VoidCallback onClose;
  const _EndedBar({
    required this.pane,
    required this.workspace,
    required this.theme,
    required this.onClose,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: context.colors.warning.withValues(alpha: 0.18),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            Icon(
              Icons.power_off_outlined,
              size: 18,
              color: context.colors.warning,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                pane.message == null
                    ? 'Session ended'
                    : 'Session ended · ${pane.message}',
                style: TextStyle(color: theme.foreground, fontSize: 13),
              ),
            ),
            TextButton(
              onPressed: () => workspace.reconnect(pane),
              child: const Text('Reconnect'),
            ),
            TextButton(onPressed: onClose, child: const Text('Close')),
          ],
        ),
      ),
    );
  }
}

/// Lays out a tab's split tree, with draggable dividers.
class SplitTreeView extends StatelessWidget {
  final TerminalWorkspace workspace;
  final PaneNode node;
  final Widget Function(PaneSession pane) buildPane;
  const SplitTreeView({
    super.key,
    required this.workspace,
    required this.node,
    required this.buildPane,
  });

  static const _grip = 8.0;

  @override
  Widget build(BuildContext context) {
    final n = node;
    if (n is LeafNode) return buildPane(n.pane);
    n as SplitNode;
    final horizontal = n.axis == Axis.horizontal;
    return LayoutBuilder(
      builder: (context, c) {
        final total = (horizontal ? c.maxWidth : c.maxHeight) - _grip;
        final first = (total * n.ratio).clamp(0.0, total);
        final line = Theme.of(context).colorScheme.outlineVariant;
        return Flex(
          direction: n.axis,
          children: [
            SizedBox(
              width: horizontal ? first : null,
              height: horizontal ? null : first,
              child: SplitTreeView(
                workspace: workspace,
                node: n.a,
                buildPane: buildPane,
              ),
            ),
            MouseRegion(
              cursor: horizontal
                  ? SystemMouseCursors.resizeColumn
                  : SystemMouseCursors.resizeRow,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onHorizontalDragUpdate: horizontal
                    ? (d) => workspace.setRatio(n, n.ratio + d.delta.dx / total)
                    : null,
                onVerticalDragUpdate: horizontal
                    ? null
                    : (d) =>
                          workspace.setRatio(n, n.ratio + d.delta.dy / total),
                child: SizedBox(
                  width: horizontal ? _grip : null,
                  height: horizontal ? null : _grip,
                  child: Center(
                    child: Container(
                      width: horizontal ? 2 : 36,
                      height: horizontal ? 36 : 2,
                      decoration: BoxDecoration(
                        color: line,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: SplitTreeView(
                workspace: workspace,
                node: n.b,
                buildPane: buildPane,
              ),
            ),
          ],
        );
      },
    );
  }
}

/// The tabs, with a status dot, a close button and a "new tab" button.
class TabStrip extends StatelessWidget {
  final TerminalWorkspace workspace;
  final VoidCallback onNewTab;
  const TabStrip({super.key, required this.workspace, required this.onNewTab});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final colors = context.colors;
    return Material(
      color: scheme.surfaceContainerHighest,
      child: SizedBox(
        height: 44,
        child: Row(
          children: [
            Expanded(
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                itemCount: workspace.tabs.length,
                itemBuilder: (context, i) {
                  final t = workspace.tabs[i];
                  final selected = i == workspace.active;
                  return ListenableBuilder(
                    listenable: t.focused,
                    builder: (context, _) {
                      final title = t.focused.title.isNotEmpty
                          ? t.focused.title
                          : '${workspace.username} ${t.id}';
                      final dot = switch (t.focused.state) {
                        PaneState.live => colors.success,
                        PaneState.connecting => colors.warning,
                        PaneState.failed => colors.danger,
                        PaneState.ended => colors.muted,
                      };
                      return Semantics(
                        button: true,
                        selected: selected,
                        label: 'Tab ${i + 1}: $title',
                        child: InkWell(
                          onTap: () => workspace.selectTab(i),
                          child: Container(
                            constraints: const BoxConstraints(
                              minWidth: 96,
                              maxWidth: 220,
                            ),
                            padding: const EdgeInsets.only(left: 12, right: 4),
                            decoration: BoxDecoration(
                              color: selected ? scheme.surface : null,
                              border: Border(
                                bottom: BorderSide(
                                  color: selected
                                      ? scheme.primary
                                      : Colors.transparent,
                                  width: 2,
                                ),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: dot,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Flexible(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: selected
                                          ? FontWeight.w600
                                          : FontWeight.w400,
                                    ),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Close tab',
                                  visualDensity: VisualDensity.compact,
                                  iconSize: 16,
                                  constraints: const BoxConstraints(
                                    minWidth: 32,
                                    minHeight: 32,
                                  ),
                                  onPressed: () => workspace.closeTab(i),
                                  icon: const Icon(Icons.close),
                                ),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  );
                },
              ),
            ),
            IconButton(
              tooltip: workspace.canAddPane
                  ? 'New tab (Ctrl+Shift+T)'
                  : 'Limit of ${TerminalWorkspace.maxPanes} terminals reached',
              onPressed: workspace.canAddPane ? onNewTab : null,
              icon: const Icon(Icons.add),
            ),
          ],
        ),
      ),
    );
  }
}

/// Keys a phone keyboard lacks, plus copy and paste. They act on the focused pane.
class ExtraKeys extends StatelessWidget {
  final PaneSession pane;
  const ExtraKeys({super.key, required this.pane});

  @override
  Widget build(BuildContext context) {
    Widget key(
      String label,
      VoidCallback onTap, {
      bool on = false,
      String? tip,
    }) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: SizedBox(
        height: 44,
        child: Tooltip(
          message: tip ?? label,
          child: (on ? FilledButton.tonal : OutlinedButton.new)(
            style: const ButtonStyle(
              minimumSize: WidgetStatePropertyAll(Size(44, 44)),
              padding: WidgetStatePropertyAll(
                EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
            onPressed: onTap,
            child: Text(label),
          ),
        ),
      ),
    );
    return ListenableBuilder(
      listenable: pane,
      builder: (context, _) => Container(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              key('Esc', () => pane.terminal.keyInput(TerminalKey.escape)),
              key('Tab', () => pane.terminal.keyInput(TerminalKey.tab)),
              key('Ctrl', pane.toggleCtrl, on: pane.ctrl),
              key('←', () => pane.terminal.keyInput(TerminalKey.arrowLeft)),
              key('↑', () => pane.terminal.keyInput(TerminalKey.arrowUp)),
              key('↓', () => pane.terminal.keyInput(TerminalKey.arrowDown)),
              key('→', () => pane.terminal.keyInput(TerminalKey.arrowRight)),
              for (final c in ['|', '~', '/', '-'])
                key(c, () => pane.terminal.textInput(c)),
              key('Copy', pane.copy, tip: 'Copy the selection'),
              key('Paste', pane.paste, tip: 'Paste'),
            ],
          ),
        ),
      ),
    );
  }
}
