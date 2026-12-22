import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';

import '../../src/api_client.dart';
import '../../src/terminal_login_store.dart';
import 'pane_session.dart';

/// A node of a tab's split tree: one shell, or two nodes side by side / stacked.
sealed class PaneNode {
  const PaneNode();
  Iterable<PaneSession> get panes;
}

class LeafNode extends PaneNode {
  final PaneSession pane;
  const LeafNode(this.pane);
  @override
  Iterable<PaneSession> get panes => [pane];
}

class SplitNode extends PaneNode {
  /// [Axis.horizontal] puts [a] left of [b]; [Axis.vertical] puts [a] above [b].
  final Axis axis;
  final PaneNode a, b;

  /// Share of the space for [a], 0..1.
  double ratio;
  SplitNode(this.axis, this.a, this.b, [this.ratio = 0.5]);
  @override
  Iterable<PaneSession> get panes => [...a.panes, ...b.panes];
}

class TermTab {
  final int id;
  PaneNode root;
  PaneSession focused;
  TermTab(this.id, this.root, this.focused);
  Iterable<PaneSession> get panes => root.panes;
}

/// Everything open in the terminal screen: the tabs, their split panes, the
/// font size, and the login that new panes use.
///
/// The password is kept in memory for as long as the screen is open, so a new
/// tab or pane does not ask again. It is written to the device keyring only
/// when the person turned on "Remember password".
class TerminalWorkspace extends ChangeNotifier {
  TerminalWorkspace(this.api, {double fontSize = 14})
    : fontSize = fontSize.clamp(minFont, maxFont).toDouble();

  final ApiClient api;
  TerminalLoginStore get store => api.terminalLogins;
  String get server => api.baseUrl;

  /// All panes of one person, matching the server's per-user cap.
  static const maxPanes = 6;
  static const minFont = 8.0, maxFont = 32.0;

  final tabs = <TermTab>[];
  int active = 0;
  double fontSize;

  /// Set once the first shell is live; the login form shows until then.
  bool entered = false;

  /// Why the first login did not work (shown on the form).
  String? startError;
  String? startCode;

  /// A pane's login was refused after the person was in (the password changed
  /// on the server): the screen asks for the password again.
  bool needPassword = false;

  String username = '';
  String? _password;
  var _remember = false;
  var _nextPane = 1;
  var _nextTab = 1;
  var _disposed = false;

  bool get hasPassword => _password != null;
  TermTab? get tab =>
      tabs.isEmpty ? null : tabs[active.clamp(0, tabs.length - 1)];
  PaneSession? get focused => tab?.focused;
  Iterable<PaneSession> get allPanes => tabs.expand((t) => t.panes);
  int get paneCount => allPanes.length;
  bool get canAddPane => paneCount < maxPanes;

  PaneSession _newPane() {
    final p = PaneSession(api, _nextPane++);
    p.addListener(() => _onPane(p));
    return p;
  }

  /// First sign-in from the form.
  Future<void> start(
    String user,
    String password, {
    required bool remember,
  }) async {
    username = user;
    _password = password;
    _remember = remember;
    startError = null;
    startCode = null;
    final pane = _newPane();
    tabs.add(TermTab(_nextTab++, LeafNode(pane), pane));
    active = 0;
    notifyListeners();
    await pane.connect(user, password);
  }

  void _onPane(PaneSession p) {
    if (_disposed) return;
    if (!entered) {
      if (p.state == PaneState.live) {
        entered = true;
        unawaited(
          store.saveLogin(
            server,
            username,
            password: _remember ? _password : null,
          ),
        );
      } else if (p.state == PaneState.failed) {
        startError = p.message;
        startCode = p.code;
        // Not inside the pane's own notification.
        scheduleMicrotask(_reset);
        return;
      }
    } else if (p.state == PaneState.failed && p.code == 'auth') {
      _passwordRefused();
    }
    notifyListeners();
  }

  /// The login stopped working: forget it everywhere and stop other panes that
  /// are still trying it, so a wrong password is not sent again and again.
  void _passwordRefused() {
    _password = null;
    needPassword = true;
    unawaited(store.forgetPassword(server));
    for (final p in allPanes) {
      p.abandon('Sign in again to open this terminal.', 'auth');
    }
  }

  /// The person typed a new password in the "sign in again" prompt.
  void supplyPassword(String password, {required bool remember}) {
    _password = password;
    _remember = remember;
    needPassword = false;
    if (remember) {
      unawaited(store.saveLogin(server, username, password: password));
    }
    for (final p in allPanes.where(
      (p) => p.state == PaneState.failed && p.code == 'auth',
    )) {
      unawaited(p.connect(username, password));
    }
    notifyListeners();
  }

  void dismissPasswordPrompt() {
    needPassword = false;
    notifyListeners();
  }

  void _reset() {
    if (_disposed) return;
    for (final p in allPanes.toList()) {
      p.dispose();
    }
    tabs.clear();
    entered = false;
    _password = null;
    notifyListeners();
  }

  // --- tabs and panes ---

  void selectTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    active = i;
    notifyListeners();
    _refocus();
  }

  /// Gives the keyboard to the focused pane once it is on screen (a pane in a
  /// hidden tab cannot take focus yet).
  void _refocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) focused?.focus.requestFocus();
    });
  }

  void cycleTab(int delta) {
    if (tabs.length > 1) selectTab((active + delta) % tabs.length);
  }

  /// Opens a tab with a new shell. Returns false at the limit.
  bool addTab() {
    final pw = _password;
    if (!canAddPane || pw == null) return false;
    final pane = _newPane();
    tabs.add(TermTab(_nextTab++, LeafNode(pane), pane));
    active = tabs.length - 1;
    _changed();
    unawaited(pane.connect(username, pw));
    return true;
  }

  /// Splits the focused pane. Returns false at the limit.
  bool split(Axis axis) {
    final t = tab, pw = _password;
    if (t == null || !canAddPane || pw == null) return false;
    final pane = _newPane();
    t.root = _replace(
      t.root,
      t.focused,
      (leaf) => SplitNode(axis, leaf, LeafNode(pane)),
    );
    t.focused = pane;
    _changed();
    unawaited(pane.connect(username, pw));
    _refocus();
    return true;
  }

  PaneNode _replace(
    PaneNode n,
    PaneSession target,
    PaneNode Function(LeafNode) swap,
  ) => switch (n) {
    LeafNode() when identical(n.pane, target) => swap(n),
    LeafNode() => n,
    SplitNode() => SplitNode(
      n.axis,
      _replace(n.a, target, swap),
      _replace(n.b, target, swap),
      n.ratio,
    ),
  };

  void focusPane(PaneSession p) {
    final t = tab;
    if (t == null || identical(t.focused, p) || !t.panes.contains(p)) return;
    t.focused = p;
    notifyListeners();
  }

  /// Moves focus to the next or previous pane of the tab.
  void cycleFocus(int delta) {
    final t = tab;
    if (t == null) return;
    final list = t.panes.toList();
    if (list.length < 2) return;
    final i = list.indexOf(t.focused);
    final next = list[(i + delta) % list.length];
    t.focused = next;
    notifyListeners();
    _refocus();
  }

  /// Closes a pane; its tab goes too when it was the last one.
  void closePane(PaneSession p) {
    final i = tabs.indexWhere((t) => t.panes.contains(p));
    if (i < 0) return;
    final t = tabs[i];
    final list = t.panes.toList();
    if (list.length == 1) {
      closeTab(i);
      return;
    }
    final at = list.indexOf(p);
    t.root = _remove(t.root, p)!;
    if (identical(t.focused, p)) t.focused = list[at == 0 ? 1 : at - 1];
    p.dispose();
    _changed();
    _refocus();
  }

  PaneNode? _remove(PaneNode n, PaneSession p) => switch (n) {
    LeafNode() => identical(n.pane, p) ? null : n,
    SplitNode() => () {
      final a = _remove(n.a, p), b = _remove(n.b, p);
      if (a == null) return b;
      if (b == null) return a;
      return SplitNode(n.axis, a, b, n.ratio);
    }(),
  };

  void closeTab(int i) {
    if (i < 0 || i >= tabs.length) return;
    final t = tabs.removeAt(i);
    for (final p in t.panes) {
      p.dispose();
    }
    if (tabs.isEmpty) {
      // Back to the form. The saved layout stays, to reopen next time.
      entered = false;
      _password = null;
      notifyListeners();
      return;
    }
    if (active > i || active >= tabs.length) {
      active = (active - 1).clamp(0, tabs.length - 1);
    }
    _changed();
    _refocus();
  }

  Future<void> reconnect(PaneSession p) async {
    final pw = _password;
    if (pw == null) {
      needPassword = true;
      notifyListeners();
      return;
    }
    await p.connect(username, pw);
  }

  void setRatio(SplitNode n, double ratio) {
    n.ratio = ratio.clamp(0.12, 0.88);
    notifyListeners();
  }

  // --- zoom ---

  void zoom(double delta) => _setFont(fontSize + delta);
  void resetZoom() => _setFont(14);
  void _setFont(double v) {
    final next = v.clamp(minFont, maxFont).toDouble();
    if (next == fontSize) return;
    fontSize = next;
    notifyListeners();
    unawaited(store.saveFontSize(next));
  }

  // --- remembering the layout ---

  /// How many panes a saved layout would open (0 when unreadable).
  static int layoutPaneCount(String json) {
    int count(Object? n, int depth) {
      if (n is! Map || depth > 5) return 0;
      if (n['p'] != null) return 1;
      return count(n['a'], depth + 1) + count(n['b'], depth + 1);
    }

    try {
      final d = jsonDecode(json);
      if (d is! Map || d['tabs'] is! List) return 0;
      return (d['tabs'] as List).fold<int>(0, (a, t) => a + count(t, 0));
    } catch (_) {
      return 0;
    }
  }

  void _changed() {
    notifyListeners();
    unawaited(store.saveLayout(server, layoutJson()));
  }

  String layoutJson() {
    Map<String, Object?> node(PaneNode n) => switch (n) {
      LeafNode() => {'p': 1},
      SplitNode() => {
        'axis': n.axis == Axis.horizontal ? 'h' : 'v',
        'ratio': double.parse(n.ratio.toStringAsFixed(3)),
        'a': node(n.a),
        'b': node(n.b),
      },
    };
    return jsonEncode({
      'v': 1,
      'active': active,
      'tabs': [for (final t in tabs) node(t.root)],
    });
  }

  /// Opens the tabs and splits of a saved layout. The pane that is live now
  /// becomes the first one, so nothing is closed and reopened.
  /// Returns false when the layout is unreadable or has nothing to add.
  bool restore(String json) {
    final pw = _password;
    final first = tab;
    if (pw == null || first == null || tabs.length != 1 || paneCount != 1) {
      return false;
    }
    final Object? d;
    try {
      d = jsonDecode(json);
    } catch (_) {
      return false;
    }
    if (d is! Map || d['tabs'] is! List) return false;
    final shapes = (d['tabs'] as List).take(maxPanes).toList();
    var budget = maxPanes;
    PaneSession? reuse = first.focused;
    final fresh = <PaneSession>[];

    PaneNode? build(Object? s, int depth) {
      if (s is! Map || depth > 5 || budget <= 0) return null;
      if (s['p'] != null) {
        budget--;
        final live = reuse;
        if (live != null) {
          reuse = null;
          return LeafNode(live);
        }
        final p = _newPane();
        fresh.add(p);
        return LeafNode(p);
      }
      final a = build(s['a'], depth + 1);
      final b = build(s['b'], depth + 1);
      if (a == null) return b;
      if (b == null) return a;
      final r = s['ratio'];
      return SplitNode(
        s['axis'] == 'v' ? Axis.vertical : Axis.horizontal,
        a,
        b,
        r is num ? r.toDouble().clamp(0.12, 0.88) : 0.5,
      );
    }

    final roots = <PaneNode>[];
    for (final s in shapes) {
      final n = build(s, 0);
      if (n != null) roots.add(n);
    }
    if (roots.isEmpty || (roots.length == 1 && roots.first is LeafNode)) {
      for (final p in fresh) {
        p.dispose();
      }
      return false;
    }
    tabs.clear();
    for (final r in roots) {
      tabs.add(TermTab(_nextTab++, r, r.panes.first));
    }
    final a = d['active'];
    active = a is int ? a.clamp(0, tabs.length - 1) : 0;
    notifyListeners();
    for (final p in fresh) {
      unawaited(p.connect(username, pw));
    }
    return true;
  }

  @override
  void dispose() {
    _disposed = true;
    _password = null;
    for (final p in allPanes.toList()) {
      p.dispose();
    }
    super.dispose();
  }
}
