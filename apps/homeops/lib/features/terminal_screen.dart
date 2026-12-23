import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/terminal_login_store.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';
import 'terminal/login_form.dart';
import 'terminal/pane_session.dart';
import 'terminal/pane_view.dart';
import 'terminal/terminal_look.dart';
import 'terminal/terminal_search.dart';
import 'terminal/workspace.dart';

/// Shells on the server, through the HomeOps API (admins only): tabs, split
/// panes, find, copy and paste, zoom, and a remembered login. A full-screen
/// page, so swiping between tabs and the on-screen keyboard do not clash.
class TerminalScreen extends StatefulWidget {
  final ApiClient api;
  const TerminalScreen({super.key, required this.api});

  @override
  State<TerminalScreen> createState() => TerminalScreenState();
}

class TerminalScreenState extends State<TerminalScreen> {
  late final TerminalWorkspace _ws = TerminalWorkspace(widget.api)
    ..addListener(_onWorkspace);

  @visibleForTesting
  TerminalWorkspace get workspace => _ws;

  SavedLogin? _saved;
  PaneSearch? _search;
  String? _offer; // a saved layout that can be reopened
  var _offerChecked = false;
  var _asking = false;
  var _disposed = false;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSaved());
  }

  Future<void> _loadSaved() async {
    final store = widget.api.terminalLogins;
    final login = await store.readLogin(widget.api.baseUrl);
    final font = await store.readFontSize();
    if (_disposed) return;
    setState(() {
      _saved = login;
      if (font != null) _ws.fontSize = font;
    });
  }

  @override
  void dispose() {
    _disposed = true;
    _search?.dispose();
    _ws.removeListener(_onWorkspace);
    _ws.dispose();
    super.dispose();
  }

  void _onWorkspace() {
    if (_disposed || !mounted) return;
    final s = _search;
    if (s != null && !identical(s.pane, _ws.focused)) {
      _closeSearch(refocus: false);
    }
    if (_ws.entered && !_offerChecked) {
      _offerChecked = true;
      unawaited(_checkOffer());
    } else if (!_ws.entered) {
      _offerChecked = false;
      _offer = null;
    }
    if (_ws.needPassword && !_asking) {
      _asking = true;
      WidgetsBinding.instance.addPostFrameCallback((_) => _askPassword());
    }
    setState(() {});
  }

  Future<void> _checkOffer() async {
    final json = await widget.api.terminalLogins.readLayout(widget.api.baseUrl);
    if (_disposed || json == null) return;
    if (TerminalWorkspace.layoutPaneCount(json) > 1) {
      setState(() => _offer = json);
    }
  }

  Future<void> _connect(String user, String password, bool remember) async {
    await _ws.start(user, password, remember: remember);
  }

  Future<void> _forgetSaved() async {
    await widget.api.terminalLogins.forgetLogin(widget.api.baseUrl);
    if (!mounted) return;
    setState(() => _saved = null);
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('Saved login forgotten.')));
  }

  // --- actions ---

  void _toast(String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  void _newTab() {
    if (!_ws.addTab()) {
      _toast(
        'You can open up to ${TerminalWorkspace.maxPanes} terminals at once.',
      );
    }
  }

  void _split(Axis axis) {
    // Side by side is too narrow on a phone, so it stacks instead.
    final a = context.isWide ? axis : Axis.vertical;
    if (!_ws.split(a)) {
      _toast(
        'You can open up to ${TerminalWorkspace.maxPanes} terminals at once.',
      );
    }
  }

  void _closeFocused() {
    final p = _ws.focused;
    if (p != null) _ws.closePane(p);
  }

  void _openSearch() {
    final p = _ws.focused;
    if (p == null) return;
    _search?.dispose();
    final theme = terminalTheme(Theme.of(context).brightness);
    setState(
      () => _search = PaneSearch(
        p,
        hitColor: theme.searchHitBackground,
        currentColor: theme.searchHitBackgroundCurrent,
      ),
    );
  }

  void _closeSearch({bool refocus = true}) {
    final s = _search;
    if (s == null) return;
    _search = null;
    s.dispose();
    if (refocus) _ws.focused?.focus.requestFocus();
    if (mounted) setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final kb = HardwareKeyboard.instance;
    final ctrl = kb.isControlPressed,
        shift = kb.isShiftPressed,
        alt = kb.isAltPressed;
    final k = e.logicalKey;
    KeyEventResult handled(VoidCallback run) {
      run();
      return KeyEventResult.handled;
    }

    if (ctrl && !alt) {
      if (k == LogicalKeyboardKey.equal || k == LogicalKeyboardKey.numpadAdd) {
        return handled(() => _ws.zoom(1));
      }
      if (k == LogicalKeyboardKey.minus ||
          k == LogicalKeyboardKey.numpadSubtract) {
        return handled(() => _ws.zoom(-1));
      }
      if (!shift &&
          (k == LogicalKeyboardKey.digit0 || k == LogicalKeyboardKey.numpad0)) {
        return handled(_ws.resetZoom);
      }
      if (k == LogicalKeyboardKey.pageDown ||
          (k == LogicalKeyboardKey.tab && !shift)) {
        return handled(() => _ws.cycleTab(1));
      }
      if (k == LogicalKeyboardKey.pageUp ||
          (k == LogicalKeyboardKey.tab && shift)) {
        return handled(() => _ws.cycleTab(-1));
      }
      if (shift) {
        if (k == LogicalKeyboardKey.keyT) return handled(_newTab);
        if (k == LogicalKeyboardKey.keyW) return handled(_closeFocused);
        if (k == LogicalKeyboardKey.keyE) {
          return handled(() => _split(Axis.horizontal));
        }
        if (k == LogicalKeyboardKey.keyO) {
          return handled(() => _split(Axis.vertical));
        }
        if (k == LogicalKeyboardKey.keyF) return handled(_openSearch);
      }
    } else if (alt && !ctrl && !shift) {
      if (k == LogicalKeyboardKey.arrowLeft ||
          k == LogicalKeyboardKey.arrowUp) {
        return handled(() => _ws.cycleFocus(-1));
      }
      if (k == LogicalKeyboardKey.arrowRight ||
          k == LogicalKeyboardKey.arrowDown) {
        return handled(() => _ws.cycleFocus(1));
      }
    }
    return KeyEventResult.ignored;
  }

  Future<void> _paneMenu(PaneSession pane, Offset at) async {
    _ws.focusPane(pane);
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(
          value: 'copy',
          enabled: pane.selectedText?.isNotEmpty ?? false,
          child: const Text('Copy'),
        ),
        const PopupMenuItem(value: 'paste', child: Text('Paste')),
        const PopupMenuItem(value: 'all', child: Text('Select all')),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'right',
          enabled: _ws.canAddPane,
          child: const Text('Split right'),
        ),
        PopupMenuItem(
          value: 'down',
          enabled: _ws.canAddPane,
          child: const Text('Split down'),
        ),
        const PopupMenuItem(value: 'find', child: Text('Find…')),
        const PopupMenuDivider(),
        const PopupMenuItem(value: 'close', child: Text('Close pane')),
      ],
    );
    switch (choice) {
      case 'copy':
        await pane.copy();
      case 'paste':
        await pane.paste();
      case 'all':
        pane.selectAll();
      case 'right':
        _split(Axis.horizontal);
      case 'down':
        _split(Axis.vertical);
      case 'find':
        _openSearch();
      case 'close':
        _ws.closePane(pane);
    }
  }

  Future<void> _askPassword() async {
    if (!mounted) return;
    final result = await showDialog<({String password, bool remember})>(
      context: context,
      builder: (context) => _PasswordDialog(
        username: _ws.username,
        canSave: widget.api.terminalLogins.canSavePassword,
      ),
    );
    _asking = false;
    if (_disposed) return;
    if (result != null && result.password.isNotEmpty) {
      _ws.supplyPassword(result.password, remember: result.remember);
    } else {
      _ws.dismissPasswordPrompt();
    }
  }

  void _showShortcuts() {
    const rows = [
      ('New tab', 'Ctrl+Shift+T'),
      ('Close pane or tab', 'Ctrl+Shift+W'),
      ('Split side by side', 'Ctrl+Shift+E'),
      ('Split stacked', 'Ctrl+Shift+O'),
      ('Next / previous tab', 'Ctrl+PageDown / PageUp'),
      ('Move between panes', 'Alt+Arrow keys'),
      ('Copy / paste', 'Ctrl+Shift+C / V'),
      ('Find', 'Ctrl+Shift+F'),
      ('Zoom in / out / reset', 'Ctrl+= / Ctrl+- / Ctrl+0'),
    ];
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Keyboard shortcuts'),
        content: SingleChildScrollView(
          child: Table(
            columnWidths: const {
              0: IntrinsicColumnWidth(),
              1: IntrinsicColumnWidth(),
            },
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              for (final (what, keys) in rows)
                TableRow(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(0, 6, 24, 6),
                      child: Text(what),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      child: Text(
                        keys,
                        style: const TextStyle(
                          fontFamily: kTerminalFont,
                          fontSize: 13,
                        ),
                      ),
                    ),
                  ],
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  // --- build ---

  @override
  Widget build(BuildContext context) {
    final ws = _ws;
    final inside = ws.entered && ws.tabs.isNotEmpty;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Terminal'),
        actions: inside ? _actions(context) : null,
      ),
      body: SafeArea(child: inside ? _workspace(context) : _login(context)),
    );
  }

  List<Widget> _actions(BuildContext context) {
    final wide = context.isWide;
    return [
      IconButton(
        tooltip: 'Find (Ctrl+Shift+F)',
        onPressed: _openSearch,
        icon: const Icon(Icons.search),
      ),
      if (wide) ...[
        IconButton(
          tooltip: 'Split right (Ctrl+Shift+E)',
          onPressed: _ws.canAddPane ? () => _split(Axis.horizontal) : null,
          icon: const Icon(Icons.vertical_split_outlined),
        ),
        IconButton(
          tooltip: 'Split down (Ctrl+Shift+O)',
          onPressed: _ws.canAddPane ? () => _split(Axis.vertical) : null,
          icon: const Icon(Icons.horizontal_split_outlined),
        ),
        IconButton(
          tooltip: 'Smaller text (Ctrl+-)',
          onPressed: () => _ws.zoom(-1),
          icon: const Icon(Icons.text_decrease),
        ),
        IconButton(
          tooltip: 'Larger text (Ctrl+=)',
          onPressed: () => _ws.zoom(1),
          icon: const Icon(Icons.text_increase),
        ),
      ],
      PopupMenuButton<String>(
        tooltip: 'More',
        onSelected: (v) {
          switch (v) {
            case 'right':
              _split(Axis.horizontal);
            case 'down':
              _split(Axis.vertical);
            case 'in':
              _ws.zoom(1);
            case 'out':
              _ws.zoom(-1);
            case 'reset':
              _ws.resetZoom();
            case 'shortcuts':
              _showShortcuts();
            case 'forget':
              unawaited(_forgetSaved());
          }
        },
        itemBuilder: (context) => [
          if (!wide) ...[
            PopupMenuItem(
              value: 'down',
              enabled: _ws.canAddPane,
              child: const Text('Split pane'),
            ),
            const PopupMenuItem(value: 'in', child: Text('Larger text')),
            const PopupMenuItem(value: 'out', child: Text('Smaller text')),
          ],
          const PopupMenuItem(value: 'reset', child: Text('Reset text size')),
          if (wide)
            const PopupMenuItem(
              value: 'shortcuts',
              child: Text('Keyboard shortcuts'),
            ),
          if (_saved != null)
            const PopupMenuItem(
              value: 'forget',
              child: Text('Forget saved login'),
            ),
        ],
      ),
    ];
  }

  Widget _login(BuildContext context) {
    if (_ws.startCode == 'terminal_disabled') {
      return const EmptyState(
        icon: Icons.terminal,
        title: 'Terminal is turned off',
        message: 'To allow it, set the SSH target in infra/.env on the server, then restart.',
        extra: CommandBox(
          'TERMINAL_SSH_HOST=host.docker.internal\ndocker compose up -d',
        ),
      );
    }
    return TerminalLoginForm(
      saved: _saved,
      canSavePassword: widget.api.terminalLogins.canSavePassword,
      unencrypted: widget.api.terminalIsUnencrypted,
      busy: _ws.tabs.isNotEmpty && !_ws.entered,
      error: _ws.startError,
      onSubmit: _connect,
      onForget: () => unawaited(_forgetSaved()),
    );
  }

  Widget _workspace(BuildContext context) {
    final ws = _ws;
    final tab = ws.tab!;
    final search = _search;
    return Column(
      children: [
        TabStrip(workspace: ws, onNewTab: _newTab),
        if (_offer != null && ws.paneCount == 1) _offerBar(context),
        if (search != null)
          _SearchBar(
            key: ValueKey(search),
            search: search,
            onClose: _closeSearch,
          ),
        Expanded(
          child: IndexedStack(
            index: ws.active.clamp(0, ws.tabs.length - 1),
            children: [
              for (final t in ws.tabs)
                KeyedSubtree(
                  key: ValueKey(t.id),
                  child: SplitTreeView(
                    workspace: ws,
                    node: t.root,
                    buildPane: (pane) => PaneView(
                      key: pane.viewKey,
                      workspace: ws,
                      pane: pane,
                      // Beside others the title says which is which; alone it
                      // would repeat the tab, so a phone leaves it out.
                      showTitleBar: t.panes.length > 1 || context.isWide,
                      canClose: t.panes.length > 1,
                      onKey: _onKey,
                      onMenu: _paneMenu,
                      onClose: () => ws.closePane(pane),
                    ),
                  ),
                ),
            ],
          ),
        ),
        if (!context.isWide) ExtraKeys(pane: tab.focused),
      ],
    );
  }

  Widget _offerBar(BuildContext context) {
    final n = TerminalWorkspace.layoutPaneCount(_offer!);
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainer,
      child: Container(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: scheme.outlineVariant)),
        ),
        padding: const EdgeInsets.fromLTRB(14, 6, 6, 6),
        child: Row(
          children: [
            Icon(Icons.history, size: 18, color: scheme.onSurfaceVariant),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                'Reopen your last layout ($n terminals)?',
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: scheme.onSurface),
              ),
            ),
            const SizedBox(width: 8),
            FilledButton.tonal(
              style: FilledButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 14),
              ),
              onPressed: () {
                final json = _offer!;
                setState(() => _offer = null);
                _ws.restore(json);
              },
              child: const Text('Reopen'),
            ),
            IconButton(
              tooltip: 'Dismiss',
              iconSize: 18,
              visualDensity: VisualDensity.compact,
              onPressed: () => setState(() => _offer = null),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchBar extends StatefulWidget {
  final PaneSearch search;
  final VoidCallback onClose;
  const _SearchBar({super.key, required this.search, required this.onClose});

  @override
  State<_SearchBar> createState() => _SearchBarState();
}

class _SearchBarState extends State<_SearchBar> {
  final _field = TextEditingController();
  late final _focus = FocusNode(
    onKeyEvent: (n, e) {
      if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
        widget.onClose();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    },
  );

  @override
  void dispose() {
    _field.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.search;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerHigh,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
        child: ListenableBuilder(
          listenable: s,
          builder: (context, _) => Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _field,
                  focusNode: _focus,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  onChanged: s.setQuery,
                  onSubmitted: (_) => s.next(),
                  decoration: const InputDecoration(
                    hintText: 'Find in this terminal',
                    isDense: true,
                    border: InputBorder.none,
                  ),
                ),
              ),
              Text(
                s.query.isEmpty
                    ? ''
                    : (s.count == 0
                          ? 'No matches'
                          : '${s.current + 1} of ${s.count}'),
                style: context.caption,
              ),
              IconButton(
                tooltip: 'Previous',
                onPressed: s.count == 0 ? null : s.previous,
                icon: const Icon(Icons.keyboard_arrow_up),
              ),
              IconButton(
                tooltip: 'Next',
                onPressed: s.count == 0 ? null : s.next,
                icon: const Icon(Icons.keyboard_arrow_down),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: widget.onClose,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Asks for the password again after the server refused it. Owns its text
/// field, so the field outlives the dialog's closing animation.
class _PasswordDialog extends StatefulWidget {
  final String username;
  final bool canSave;
  const _PasswordDialog({required this.username, required this.canSave});

  @override
  State<_PasswordDialog> createState() => _PasswordDialogState();
}

class _PasswordDialogState extends State<_PasswordDialog> {
  final _pass = TextEditingController();
  var _remember = false;

  @override
  void dispose() {
    _pass.dispose();
    super.dispose();
  }

  void _done(bool ok) => Navigator.pop(
    context,
    ok ? (password: _pass.text, remember: _remember) : null,
  );

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Sign in again'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'The server did not accept the password for ${widget.username}.',
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _pass,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            onSubmitted: (_) => _done(true),
            decoration: const InputDecoration(labelText: 'Password'),
          ),
          if (widget.canSave)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _remember,
              onChanged: (v) => setState(() => _remember = v ?? false),
              title: const Text('Remember password on this device'),
            ),
        ],
      ),
      actions: [
        TextButton(onPressed: () => _done(false), child: const Text('Cancel')),
        FilledButton(
          onPressed: () => _done(true),
          child: const Text('Connect'),
        ),
      ],
    );
  }
}
