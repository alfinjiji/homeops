import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xterm/xterm.dart';

import '../../src/api_client.dart';

enum PaneState { connecting, live, ended, failed }

/// One shell: a terminal, its WebSocket and what state it is in. A tab holds
/// one or more of these (split panes); each has its own SSH login on the
/// server, so closing one never disturbs the others.
class PaneSession extends ChangeNotifier {
  PaneSession(this.api, this.number) {
    terminal.onOutput = _typed;
    terminal.onResize = (w, h, pw, ph) {
      _sendResize();
      _sizeChanged(w, h);
    };
    terminal.onTitleChange = (t) {
      title = t.trim();
      notifyListeners();
    };
  }

  final ApiClient api;

  /// 1, 2, 3 … in the order panes were opened; the fallback tab title.
  final int number;
  final terminal = Terminal(maxLines: 10000);
  final controller = TerminalController();
  final focus = FocusNode();
  final scroll = ScrollController();

  /// Columns × rows, for the title bar. Updated after the frame: the terminal
  /// reports a resize while the view is being laid out.
  late final size = ValueNotifier<(int, int)>((terminal.viewWidth, terminal.viewHeight));

  /// Keeps this pane's view (and its scroll and focus) when a split moves it
  /// to a different place in the widget tree.
  final viewKey = GlobalKey();

  PaneState state = PaneState.connecting;

  /// Why it ended or failed, for the person to read.
  String? message;

  /// Machine-readable failure from the server: `auth`, `host_key`,
  /// `unreachable`, `rate_limited`, or `terminal_disabled` from the ticket call.
  String? code;

  /// Set by the shell (a title escape sequence), e.g. `user@host: ~/dir`.
  String title = '';

  /// Ctrl is armed from the on-screen keys: the next letter becomes Ctrl+letter.
  bool ctrl = false;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  Sink<List<int>>? _decoder;
  var _generation = 0;
  var _disposed = false;

  bool get live => state == PaneState.live;

  void _typed(String data) {
    var out = data;
    if (ctrl && data.length == 1) {
      final c = data.toLowerCase().codeUnitAt(0);
      if (c >= 0x40 && c <= 0x7e) out = String.fromCharCode(c & 0x1f);
      ctrl = false;
      notifyListeners();
    }
    if (live) _channel?.sink.add(utf8.encode(out));
  }

  void _sizeChanged(int w, int h) {
    void set() {
      if (!_disposed) size.value = (w, h);
    }

    try {
      WidgetsBinding.instance.addPostFrameCallback((_) => set());
    } catch (_) {
      set(); // no binding (a plain unit test)
    }
  }

  void _sendResize() {
    if (live) {
      _channel?.sink.add(
        jsonEncode({
          'type': 'resize',
          'cols': terminal.viewWidth,
          'rows': terminal.viewHeight,
        }),
      );
    }
  }

  void toggleCtrl() {
    ctrl = !ctrl;
    notifyListeners();
  }

  /// Opens the shell. Safe to call again to reconnect.
  Future<void> connect(String username, String password) async {
    _teardown();
    final gen = ++_generation;
    state = PaneState.connecting;
    message = null;
    code = null;
    notifyListeners();
    try {
      final ticket = await api.createTerminalTicket();
      if (gen != _generation) return;
      final channel = api.openTerminalSocket(ticket);
      _channel = channel;
      await channel.ready;
      if (gen != _generation) {
        unawaited(channel.sink.close());
        return;
      }
      _decoder = utf8.decoder.startChunkedConversion(_TerminalSink(terminal));
      channel.sink.add(
        jsonEncode({
          'type': 'login',
          'username': username,
          'password': password,
          'cols': terminal.viewWidth,
          'rows': terminal.viewHeight,
        }),
      );
      _sub = channel.stream.listen(
        (m) => _onMessage(gen, m),
        onDone: () => _onDone(gen),
        onError: (_) => _onDone(gen),
      );
    } on ApiException catch (e) {
      if (gen == _generation) {
        _fail(e.code == 'terminal_disabled' ? null : e.message, e.code);
      }
    } catch (_) {
      if (gen == _generation) {
        _fail(
          'Could not open a terminal. Check the connection. If other terminals are open, '
              'the server may have reached its limit.',
          'unreachable',
        );
      }
    }
  }

  void _onMessage(int gen, dynamic m) {
    if (_disposed || gen != _generation) return;
    if (m is String) {
      final Object? j;
      try {
        j = jsonDecode(m);
      } catch (_) {
        return;
      }
      if (j is! Map) return;
      switch (j['type']) {
        case 'ready':
          // The screen is not cleared: that left the cursor where the greeting
          // had put it, so the prompt came up low on an empty screen.
          state = PaneState.live;
          message = null;
          code = null;
          notifyListeners();
          _sendResize(); // the size may have settled while logging in
          focus.requestFocus();
        case 'error':
          final text = j['message']?.toString() ?? 'The terminal closed.';
          final why = j['code']?.toString();
          if (live) {
            _end(text);
          } else {
            _fail(text, why);
          }
        case 'exit':
          _end(switch (j['reason']) {
            'idle' => 'Closed after a period without input.',
            'max_time' => 'The session reached its time limit.',
            'not_admin' => 'Your admin access ended.',
            _ => null,
          });
      }
    } else if (m is List<int>) {
      _decoder?.add(m);
    }
  }

  void _onDone(int gen) {
    if (_disposed || gen != _generation) return;
    if (live) {
      _end(null);
    } else if (state == PaneState.connecting) {
      _fail('The connection closed before the login finished.', 'unreachable');
    }
  }

  void _fail(String? text, String? why) {
    _teardown();
    if (_disposed) return;
    state = PaneState.failed;
    message = text;
    code = why;
    notifyListeners();
  }

  void _end(String? note) {
    _teardown();
    if (_disposed) return;
    state = PaneState.ended;
    message = note;
    notifyListeners();
  }

  /// Stops a login still in progress (another pane found the password wrong).
  void abandon(String text, String why) {
    if (state == PaneState.connecting) {
      _generation++;
      _fail(text, why);
    }
  }

  void _teardown() {
    _sub?.cancel();
    _sub = null;
    _channel?.sink.close();
    _channel = null;
    _decoder = null;
  }

  /// What is selected, or null.
  String? get selectedText {
    final r = controller.selection;
    return r == null ? null : terminal.buffer.getText(r);
  }

  Future<void> copy() async {
    final t = selectedText;
    if (t != null && t.isNotEmpty) {
      await Clipboard.setData(ClipboardData(text: t));
    }
  }

  Future<void> paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text != null && text.isNotEmpty && live) {
      terminal.paste(text);
      controller.clearSelection();
    }
  }

  void selectAll() {
    controller.setSelection(
      terminal.buffer.createAnchor(
        0,
        terminal.buffer.height - terminal.viewHeight,
      ),
      terminal.buffer.createAnchor(
        terminal.viewWidth,
        terminal.buffer.height - 1,
      ),
      mode: SelectionMode.line,
    );
  }

  /// Ends the shell (the person closed the pane or tab).
  void close() {
    _generation++;
    _teardown();
  }

  @override
  void dispose() {
    _disposed = true;
    close();
    controller.dispose();
    size.dispose();
    focus.dispose();
    scroll.dispose();
    super.dispose();
  }
}

/// Feeds decoded output to the terminal.
class _TerminalSink implements Sink<String> {
  final Terminal _t;
  _TerminalSink(this._t);
  @override
  void add(String data) => _t.write(data);
  @override
  void close() {}
}
