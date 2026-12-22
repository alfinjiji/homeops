import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xterm/xterm.dart';

import '../src/api_client.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';

enum _Phase { login, connecting, live, ended }

/// A shell on the server, through the HomeOps API (admins only). A full-screen
/// page, so swiping between tabs and the on-screen keyboard do not clash.
/// The SSH password is typed here each time and never saved.
class TerminalScreen extends StatefulWidget {
  final ApiClient api;
  const TerminalScreen({super.key, required this.api});

  @override
  State<TerminalScreen> createState() => _TerminalScreenState();
}

class _TerminalScreenState extends State<TerminalScreen> {
  final _terminal = Terminal(maxLines: 5000);
  final _user = TextEditingController();
  final _pass = TextEditingController();
  final _focus = FocusNode();
  _Phase _phase = _Phase.login;
  String? _error;
  String? _endNote;
  bool _disabled = false;
  bool _ctrl = false;
  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _sub;
  late final Sink<String> _screen = _TerminalSink(_terminal);
  late final _decoder = utf8.decoder.startChunkedConversion(_screen);

  @override
  void initState() {
    super.initState();
    _terminal.onOutput = _typed;
    _terminal.onResize = (w, h, pw, ph) => _send(jsonEncode({'type': 'resize', 'cols': w, 'rows': h}));
  }

  @override
  void dispose() {
    _close();
    _user.dispose();
    _pass.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _close() {
    _sub?.cancel();
    _sub = null;
    _channel?.sink.close();
    _channel = null;
  }

  void _send(Object data) {
    if (_phase == _Phase.live) _channel?.sink.add(data);
  }

  /// What the person types or taps. With Ctrl armed, one letter becomes the
  /// matching control character (Ctrl-C and so on).
  void _typed(String data) {
    var out = data;
    if (_ctrl && data.length == 1) {
      final c = data.toLowerCase().codeUnitAt(0);
      if (c >= 0x40 && c <= 0x7e) out = String.fromCharCode(c & 0x1f);
      setState(() => _ctrl = false);
    }
    _send(utf8.encode(out));
  }

  Future<void> _connect() async {
    if (_user.text.trim().isEmpty || _pass.text.isEmpty) {
      setState(() => _error = 'Enter the username and password.');
      return;
    }
    setState(() {
      _phase = _Phase.connecting;
      _error = null;
    });
    try {
      final ticket = await widget.api.createTerminalTicket();
      final channel = widget.api.openTerminalSocket(ticket);
      _channel = channel;
      await channel.ready;
      channel.sink.add(jsonEncode({
        'type': 'login',
        'username': _user.text.trim(),
        'password': _pass.text,
        'cols': _terminal.viewWidth,
        'rows': _terminal.viewHeight,
      }));
      _sub = channel.stream.listen(_onMessage, onDone: _onDone, onError: (_) => _onDone());
    } on ApiException catch (e) {
      _failed(e.code == 'terminal_disabled' ? null : e.message, disabled: e.code == 'terminal_disabled');
    } catch (_) {
      _failed('Could not open the terminal. Check the connection and try again.');
    }
  }

  void _failed(String? message, {bool disabled = false}) {
    _close();
    if (!mounted) return;
    setState(() {
      _phase = _Phase.login;
      _disabled = disabled;
      _error = message;
    });
  }

  void _onMessage(dynamic m) {
    if (!mounted) return;
    if (m is String) {
      final j = jsonDecode(m);
      if (j is! Map) return;
      switch (j['type']) {
        case 'ready':
          _pass.clear(); // not kept
          setState(() => _phase = _Phase.live);
          _terminal.buffer.clear();
          _focus.requestFocus();
        case 'error':
          final message = j['message']?.toString() ?? 'The terminal closed.';
          if (_phase == _Phase.live) {
            _end(message);
          } else {
            _failed(message);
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
      _decoder.add(m);
    }
  }

  void _onDone() {
    if (!mounted) return;
    if (_phase == _Phase.live) {
      _end(null);
    } else if (_phase == _Phase.connecting) {
      _failed('The connection closed before the login finished.');
    }
  }

  void _end(String? note) {
    _close();
    setState(() {
      _phase = _Phase.ended;
      _endNote = note;
    });
  }

  @override
  Widget build(BuildContext context) {
    final live = _phase == _Phase.live;
    final ended = _phase == _Phase.ended;
    final colors = context.colors;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Terminal'),
        actions: [
          if (live || ended)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: StatusPill(
                  label: live ? 'Connected' : 'Session ended',
                  color: live ? colors.success : colors.warning),
            ),
          if (ended)
            TextButton(
              onPressed: () => setState(() {
                _terminal.buffer.clear();
                _phase = _Phase.login;
                _error = null;
              }),
              child: const Text('Reconnect'),
            ),
        ],
      ),
      body: SafeArea(
        child: live || ended
            ? Column(
                children: [
                  if (ended && _endNote != null) NoticeBanner(_endNote!),
                  Expanded(
                    child: TerminalView(
                      _terminal,
                      focusNode: _focus,
                      autofocus: true,
                      readOnly: ended,
                      textStyle: const TerminalStyle(fontSize: 13, fontFamily: 'monospace'),
                      padding: const EdgeInsets.all(8),
                    ),
                  ),
                  if (live && !context.isWide) _keys(),
                ],
              )
            : _login(context),
      ),
    );
  }

  /// Keys a phone keyboard lacks.
  Widget _keys() {
    Widget key(String label, VoidCallback onTap, {bool on = false}) => Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
          child: SizedBox(
            height: 44,
            child: (on ? FilledButton.tonal : OutlinedButton.new)(
              style: ButtonStyle(
                  minimumSize: const WidgetStatePropertyAll(Size(44, 44)),
                  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10))),
              onPressed: onTap,
              child: Text(label),
            ),
          ),
        );
    return Container(
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(children: [
          key('Esc', () => _terminal.keyInput(TerminalKey.escape)),
          key('Tab', () => _terminal.keyInput(TerminalKey.tab)),
          key('Ctrl', () => setState(() => _ctrl = !_ctrl), on: _ctrl),
          key('←', () => _terminal.keyInput(TerminalKey.arrowLeft)),
          key('↑', () => _terminal.keyInput(TerminalKey.arrowUp)),
          key('↓', () => _terminal.keyInput(TerminalKey.arrowDown)),
          key('→', () => _terminal.keyInput(TerminalKey.arrowRight)),
          for (final c in ['|', '~', '/', '-']) key(c, () => _terminal.textInput(c)),
        ]),
      ),
    );
  }

  Widget _login(BuildContext context) {
    if (_disabled) {
      return const EmptyState(
        icon: Icons.terminal,
        title: 'Terminal is turned off',
        message: 'To allow it, set the SSH target in infra/.env on the server, then restart.',
        extra: CommandBox('TERMINAL_SSH_HOST=host.docker.internal\ndocker compose up -d'),
      );
    }
    final busy = _phase == _Phase.connecting;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('Sign in to the server',
                  style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text('Use your server’s SSH account. The password is not saved.',
                  style: context.caption),
              if (widget.api.terminalIsUnencrypted)
                const NoticeBanner(
                    'This address is not encrypted. Your password crosses the home network in '
                    'clear text. Use the Tailscale address to protect it.'),
              const SizedBox(height: 16),
              TextField(
                controller: _user,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Username'),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _pass,
                enabled: !busy,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _connect(),
                decoration: const InputDecoration(labelText: 'Password'),
              ),
              if (_error != null) ...[
                const SizedBox(height: 12),
                InlineError(_error!),
              ],
              const SizedBox(height: 16),
              FilledButton(
                onPressed: busy ? null : _connect,
                child: busy ? const BusyIndicator() : const Text('Connect'),
              ),
            ],
          ),
        ),
      ),
    );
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
