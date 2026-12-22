import 'dart:async';
import 'dart:convert';
import 'dart:io' show stderr;
import 'dart:math';
import 'dart:typed_data';

import 'package:dartssh2/dartssh2.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'security.dart';

/// Why a terminal login did not work.
enum LoginFailure { auth, hostKey, unreachable }

class TerminalLoginException implements Exception {
  final LoginFailure kind;
  const TerminalLoginException(this.kind);
}

/// An open shell on the server.
abstract class SshShell {
  /// Everything the shell prints (output and errors together).
  Stream<List<int>> get output;
  void write(List<int> data);
  void resize(int cols, int rows);

  /// Completes when the session is over.
  Future<void> get done;
  Future<void> close();
}

/// Opens a shell on the server over SSH. The real one uses `dartssh2`; tests
/// use a fake, so they need no SSH server.
abstract class TerminalBackend {
  /// [trustHostKey] gets the server's key fingerprint (`SHA256:…`) and answers
  /// whether to go on. Throws [TerminalLoginException].
  Future<SshShell> open({
    required String host,
    required int port,
    required String username,
    required String password,
    required int cols,
    required int rows,
    required Future<bool> Function(String fingerprint) trustHostKey,
  });
}

class DartSshBackend implements TerminalBackend {
  const DartSshBackend();

  @override
  Future<SshShell> open({
    required String host,
    required int port,
    required String username,
    required String password,
    required int cols,
    required int rows,
    required Future<bool> Function(String fingerprint) trustHostKey,
  }) async {
    SSHClient? client;
    var keyRefused = false;
    try {
      final socket = await SSHSocket.connect(host, port, timeout: const Duration(seconds: 10));
      client = SSHClient(
        socket,
        username: username,
        onPasswordRequest: () => password,
        onVerifyHostKey: (type, fingerprint) async {
          final ok = await trustHostKey(utf8.decode(fingerprint, allowMalformed: true));
          keyRefused = !ok;
          return ok;
        },
      );
      await client.authenticated;
      final session = await client.shell(pty: SSHPtyConfig(width: cols, height: rows));
      return _DartSshShell(client, session);
    } catch (e) {
      client?.close();
      if (keyRefused || e is SSHHostkeyError) {
        throw const TerminalLoginException(LoginFailure.hostKey);
      }
      if (e is SSHAuthError) throw const TerminalLoginException(LoginFailure.auth);
      throw const TerminalLoginException(LoginFailure.unreachable);
    }
  }
}

class _DartSshShell implements SshShell {
  final SSHClient _client;
  final SSHSession _session;
  final _out = StreamController<List<int>>();
  _DartSshShell(this._client, this._session) {
    var open = 2;
    void end() {
      if (--open == 0) _out.close();
    }

    _session.stdout.listen(_out.add, onDone: end, onError: (_) => end());
    _session.stderr.listen(_out.add, onDone: end, onError: (_) => end());
  }

  @override
  Stream<List<int>> get output => _out.stream;
  @override
  void write(List<int> data) => _session.write(Uint8List.fromList(data));
  @override
  void resize(int cols, int rows) => _session.resizeTerminal(cols, rows);
  @override
  Future<void> get done => _session.done;
  @override
  Future<void> close() async {
    _session.close();
    _client.close();
  }
}

/// Time limits of a terminal session; tests shorten them.
class TerminalLimits {
  final Duration loginWait, idle, maxSession, adminRecheck, ticketLife;
  const TerminalLimits({
    this.loginWait = const Duration(seconds: 30),
    this.idle = const Duration(minutes: 10),
    this.maxSession = const Duration(hours: 1),
    this.adminRecheck = const Duration(minutes: 1),
    this.ticketLife = const Duration(seconds: 30),
  });
}

class _Ticket {
  final String userId, householdId;
  final DateTime expires;
  const _Ticket(this.userId, this.householdId, this.expires);
}

/// Server → Tasks → Terminal: a shell on the server, through the API.
///
/// The app asks for a single-use ticket (an authenticated call), then opens a
/// WebSocket with it, because a browser cannot set a header on a WebSocket.
/// The first message carries the server's SSH login, which is used once and
/// never stored or logged. The SSH target comes only from the environment.
class TerminalHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final TerminalBackend backend;
  final TerminalLimits limits;
  final _tickets = <String, _Ticket>{};
  // Every tab or split pane takes a ticket, a socket and a login, so these are
  // generous; a wrong password still stops after a handful of tries per pane.
  final _ticketLimiter = RateLimiter(maxAttempts: 30);
  final _loginLimiter = RateLimiter(maxAttempts: 15);
  final _socketLimiter = RateLimiter(maxAttempts: 60);
  var _open = 0;
  final _openByUser = <String, int>{};

  /// One person may hold at most this many sessions, so they cannot use up
  /// the whole server's allowance.
  static const maxPerUser = 6;
  int get maxOpen => config.terminalMaxSessions;
  static const _maxFrame = 64 * 1024;

  TerminalHandler(this.db, this.config, this.auth,
      {TerminalBackend? backend, this.limits = const TerminalLimits()})
      : backend = backend ?? const DartSshBackend();

  DateTime _now() => DateTime.now().toUtc();

  bool get enabled => config.terminalSshHost != null;

  void _requireEnabled() {
    if (!enabled) {
      throw const ApiException(503, 'terminal_disabled',
          'The terminal is turned off. Set TERMINAL_SSH_HOST on the server to allow it.');
    }
  }

  /// POST /server/terminal/tickets (admin).
  Future<Response> ticket(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null, adminOnly: true);
    _requireEnabled();
    if (!_ticketLimiter.allow(user.id, _now())) throw ApiException.tooManyRequests();
    final now = _now();
    _tickets.removeWhere((_, t) => t.expires.isBefore(now));
    final ticket = randomToken(32);
    _tickets[ticket] = _Ticket(user.id, hid, now.add(limits.ticketLife));
    return jsonOk({'ticket': ticket, 'expires_in': limits.ticketLife.inSeconds});
  }

  /// GET /server/terminal/socket?ticket=… (WebSocket). Not behind the usual
  /// bearer check: the ticket is the credential.
  Future<Response> socket(Request req) async {
    _requireEnabled();
    final now = _now();
    if (!_socketLimiter.allow(clientIp(req), now)) throw ApiException.tooManyRequests();
    final ticket = _tickets.remove(req.url.queryParameters['ticket']);
    if (ticket == null || ticket.expires.isBefore(now)) {
      throw ApiException.unauthorized('invalid or expired ticket');
    }
    if (_open >= maxOpen || (_openByUser[ticket.userId] ?? 0) >= maxPerUser) {
      throw const ApiException(503, 'terminal_busy',
          'Too many terminals are open. Close a tab or pane and try again.');
    }
    final handler = webSocketHandler((WebSocketChannel channel, String? _) {
      unawaited(_Session(this, channel, ticket).run());
    });
    return await handler(req);
  }

  Future<bool> _isAdmin(_Ticket t) async {
    final row = await db.queryOne('''
      SELECT 1 AS ok FROM household_members hm JOIN users u ON u.id = hm.user_id
      WHERE hm.household_id=@h::uuid AND hm.user_id=@u::uuid AND hm.role='admin' AND u.is_active
    ''', {'h': t.householdId, 'u': t.userId});
    return row != null;
  }

  /// First use of a server's key is trusted and remembered; a different key
  /// later is refused.
  Future<bool> _trust(String target, String fingerprint) async {
    final row = await db.queryOne('''
      INSERT INTO terminal_host_keys(target, fingerprint) VALUES (@t, @f)
      ON CONFLICT (target) DO UPDATE SET target = EXCLUDED.target
      RETURNING fingerprint
    ''', {'t': target, 'f': fingerprint});
    return row!['fingerprint'] == fingerprint;
  }
}

class _Session {
  final TerminalHandler h;
  final WebSocketChannel ch;
  final _Ticket ticket;
  _Session(this.h, this.ch, this.ticket);

  SshShell? _shell;
  var _connecting = false;
  var _closed = false;
  var _opened = false;
  late final DateTime _started = DateTime.now();
  late DateTime _lastInput = _started;
  final _timers = <Timer>[];
  final _sessionId = _newUuid();
  String _sshUser = '';

  void _text(Map<String, Object?> m) {
    if (!_closed) ch.sink.add(jsonEncode(m));
  }

  Future<void> run() async {
    h._open++;
    h._openByUser[ticket.userId] = (h._openByUser[ticket.userId] ?? 0) + 1;
    _timers.add(Timer(h.limits.loginWait, () {
      if (_shell == null) _finish('login_timeout', 'No login was sent.');
    }));
    ch.stream.listen(
      _onMessage,
      onDone: () => _finish('client'),
      onError: (_) => _finish('client'),
    );
  }

  void _onMessage(Object? m) {
    if (_closed) return;
    final shell = _shell;
    if (shell == null) {
      if (_connecting) return;
      if (m is! String || m.length > 4096) {
        _finish('bad_message', 'Send the login first.');
      } else {
        unawaited(_login(m));
      }
      return;
    }
    _lastInput = DateTime.now();
    if (m is List<int>) {
      if (m.length > TerminalHandler._maxFrame) return;
      shell.write(m);
    } else if (m is String && m.length <= 256) {
      try {
        final j = jsonDecode(m);
        if (j is Map && j['type'] == 'resize') shell.resize(_dim(j['cols'], 80), _dim(j['rows'], 24));
      } catch (_) {}
    }
  }

  int _dim(Object? v, int fallback) => v is int ? v.clamp(1, 500) : fallback;

  Future<void> _login(String text) async {
    _connecting = true;
    final Map<String, Object?> j;
    try {
      final d = jsonDecode(text);
      if (d is! Map || d['type'] != 'login') throw const FormatException();
      j = d.cast<String, Object?>();
    } catch (_) {
      return _finish('bad_message', 'Send the login first.');
    }
    final user = j['username'], pass = j['password'];
    if (user is! String || user.isEmpty || user.length > 64 || pass is! String || pass.isEmpty ||
        pass.length > 256) {
      return _finish('bad_login', 'Enter the username and password.');
    }
    final now = h._now();
    if (!h._loginLimiter.allow(ticket.userId, now)) {
      return _finish('rate_limited', 'Too many attempts. Wait a few minutes and try again.',
          'rate_limited');
    }
    final host = h.config.terminalSshHost!;
    final port = h.config.terminalSshPort;
    try {
      final shell = await h.backend.open(
        host: host,
        port: port,
        username: user,
        password: pass,
        cols: _dim(j['cols'], 80),
        rows: _dim(j['rows'], 24),
        trustHostKey: (fp) => h._trust('$host:$port', fp),
      );
      if (_closed) {
        await shell.close();
        return;
      }
      if (!await h._isAdmin(ticket)) {
        await shell.close();
        return _finish('not_admin', 'Only admins may use the terminal.');
      }
      _shell = shell;
      _sshUser = user;
      h._loginLimiter.reset(ticket.userId);
      unawaited(shell.done.then((_) => _finish('ssh_closed'), onError: (_) => _finish('ssh_closed')));
      _opened = true;
      await audit(h.db, ticket.householdId, ticket.userId, 'terminal', _sessionId, 'opened',
          {'ssh_user': _sshUser});
      // "ready" goes first, then the shell's first output (the greeting and the
      // prompt). The output used to be forwarded while the audit row was being
      // written, so it reached the app ahead of "ready" and was wiped by it,
      // leaving the prompt low on an empty screen. The shell's output stream
      // holds what it says until it is listened to.
      _text({'type': 'ready'});
      shell.output.listen((b) {
        if (!_closed) ch.sink.add(b is Uint8List ? b : Uint8List.fromList(b));
      }, onError: (_) {});
      _startTimers();
    } on TerminalLoginException catch (e) {
      _finish('login_failed', switch (e.kind) {
        LoginFailure.auth => 'Wrong username or password.',
        LoginFailure.hostKey =>
          'The server’s SSH key has changed, so the connection was refused. '
              'If you expected that, clear it in the database table terminal_host_keys.',
        LoginFailure.unreachable => 'Could not reach the server’s SSH service.',
      }, switch (e.kind) {
        LoginFailure.auth => 'auth',
        LoginFailure.hostKey => 'host_key',
        LoginFailure.unreachable => 'unreachable',
      });
    } catch (e) {
      // The type only: the text of an error could hold what was typed.
      stderr.writeln('terminal failed to start: ${e.runtimeType}');
      _finish('error', 'The terminal failed to start.');
    }
  }

  void _startTimers() {
    _timers.add(Timer.periodic(h.limits.adminRecheck, (_) async {
      if (!await h._isAdmin(ticket)) _finish('not_admin', 'Your admin access ended.');
    }));
    // Often enough for the shorter limit, but not more than every 15 seconds.
    final shorter = h.limits.idle < h.limits.maxSession ? h.limits.idle : h.limits.maxSession;
    final check = shorter ~/ 4 < const Duration(seconds: 15) ? shorter ~/ 4 : const Duration(seconds: 15);
    _timers.add(Timer.periodic(check, (_) {
      final now = DateTime.now();
      if (now.difference(_lastInput) >= h.limits.idle) {
        _finish('idle', 'Closed after ${h.limits.idle.inMinutes} minutes without input.');
      } else if (now.difference(_started) >= h.limits.maxSession) {
        _finish('max_time', 'The session reached its time limit.');
      }
    }));
  }

  void _finish(String reason, [String? message, String? code]) {
    if (_closed) return;
    _closed = true;
    h._open--;
    final mine = (h._openByUser[ticket.userId] ?? 1) - 1;
    if (mine <= 0) {
      h._openByUser.remove(ticket.userId);
    } else {
      h._openByUser[ticket.userId] = mine;
    }
    for (final t in _timers) {
      t.cancel();
    }
    if (message != null) {
      ch.sink.add(jsonEncode({'type': 'error', 'reason': reason, 'message': message, if (code != null) 'code': code}));
    } else {
      ch.sink.add(jsonEncode({'type': 'exit', 'reason': reason}));
    }
    unawaited(_shell?.close());
    unawaited(ch.sink.close());
    if (_opened) {
      unawaited(audit(h.db, ticket.householdId, ticket.userId, 'terminal', _sessionId, 'closed', {
        'reason': reason,
        'seconds': DateTime.now().difference(_started).inSeconds,
      }).catchError((Object _) {}));
    }
  }
}

/// A random version-4 UUID, the id of one session in the audit trail.
String _newUuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}
