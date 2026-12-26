import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:homeops_api/src/app.dart';
import 'package:homeops_api/src/auth_service.dart';
import 'package:homeops_api/src/config.dart';
import 'package:homeops_api/src/db.dart';
import 'package:homeops_api/src/postgres_db.dart';
import 'package:homeops_api/src/terminal.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class FakeShell implements SshShell {
  final out = StreamController<List<int>>();
  final written = <List<int>>[];
  final sizes = <(int, int)>[];
  final finished = Completer<void>();
  var closed = false;
  @override
  Stream<List<int>> get output => out.stream;
  @override
  void write(List<int> data) => written.add(data);
  @override
  void resize(int cols, int rows) => sizes.add((cols, rows));
  @override
  Future<void> get done => finished.future;
  @override
  Future<void> close() async {
    closed = true;
    if (!finished.isCompleted) finished.complete();
  }
}

class FakeBackend implements TerminalBackend {
  final opened = <Map<String, Object?>>[];
  final shells = <FakeShell>[];
  LoginFailure? fail;
  String? greeting;
  String fingerprint = 'SHA256:first';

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
    opened.add({'host': host, 'port': port, 'user': username, 'pass': password, 'cols': cols, 'rows': rows});
    if (!await trustHostKey(fingerprint)) throw const TerminalLoginException(LoginFailure.hostKey);
    if (password == 'wrong') throw const TerminalLoginException(LoginFailure.auth);
    if (fail != null) throw TerminalLoginException(fail!);
    final shell = FakeShell();
    // The shell has already greeted by the time the login completes.
    if (greeting != null) shell.out.add(utf8.encode(greeting!));
    shells.add(shell);
    return shell;
  }
}

/// A WebSocket client that keeps what it receives.
class Client {
  final WebSocketChannel ch;
  final got = <Object?>[];
  final _waiting = <Completer<void>>[];
  var closed = false;
  Client(this.ch) {
    ch.stream.listen((m) {
      got.add(m);
      _wake();
    }, onDone: () {
      closed = true;
      _wake();
    }, onError: (_) {
      closed = true;
      _wake();
    });
  }
  void _wake() {
    for (final c in _waiting.toList()) {
      if (!c.isCompleted) c.complete();
    }
    _waiting.clear();
  }

  Future<void> until(bool Function() test) async {
    final end = DateTime.now().add(const Duration(seconds: 5));
    while (!test()) {
      if (DateTime.now().isAfter(end)) fail('timed out; got $got');
      final c = Completer<void>();
      _waiting.add(c);
      await c.future.timeout(const Duration(milliseconds: 100), onTimeout: () {});
    }
  }

  List<Map<String, dynamic>> get json =>
      [for (final m in got) if (m is String) jsonDecode(m) as Map<String, dynamic>];
  void login({String user = 'sam', String pass = 'secret-pass'}) => ch.sink.add(
      jsonEncode({'type': 'login', 'username': user, 'password': pass, 'cols': 100, 'rows': 30}));
}

void main() {
  final dbUrl = Platform.environment['DATABASE_URL'];
  group('terminal (fake SSH, real Postgres)',
      skip: dbUrl == null ? 'DATABASE_URL not set' : false, () {
    late PostgresDb db;
    late HttpServer server;
    late String base, wsBase, admin, member;
    late Config config;
    late String hid;
    late FakeBackend backend;

    Future<(int, Map<String, dynamic>)> call(String method, String path,
        {String? token}) async {
      final req = http.Request(method, Uri.parse('$base$path'));
      if (token != null) req.headers['authorization'] = 'Bearer $token';
      final r = await http.Response.fromStream(await req.send());
      return (r.statusCode, r.body.isEmpty ? <String, dynamic>{} : jsonDecode(r.body) as Map<String, dynamic>);
    }

    Future<String> ticket() async => (await call('POST', '/server/terminal/tickets', token: admin)).$2['ticket'] as String;

    Future<Client> connect([String? t]) async {
      final ch = WebSocketChannel.connect(Uri.parse('$wsBase/server/terminal/socket?ticket=${t ?? await ticket()}'));
      await ch.ready;
      return Client(ch);
    }

    Future<void> serve(Config c, {TerminalLimits limits = const TerminalLimits()}) async {
      await server.close(force: true);
      config = c;
      server = await shelf_io.serve(
          HomeOpsApp(c, db, terminalBackend: backend, terminalLimits: limits).call, '127.0.0.1', 0);
      base = 'http://127.0.0.1:${server.port}';
      wsBase = 'ws://127.0.0.1:${server.port}';
    }

    Config configWith({String? host = 'host.test', int maxSessions = 8}) => Config(
        databaseUrl: dbUrl!,
        jwtSecret: 'integration-test-secret-0123456789',
        migrationsDir: 'migrations',
        terminalSshHost: host,
        terminalSshPort: 2222,
        terminalMaxSessions: maxSessions);

    Future<String> signIn(String email) async {
      final r = await http.post(Uri.parse('$base/auth/login'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'email': email, 'password': 'admin-password-1'}));
      return jsonDecode(r.body)['access_token'] as String;
    }

    setUpAll(() async {
      db = await PostgresDb.open(dbUrl!);
      await runMigrations(db, 'migrations');
      await db.query('''
        TRUNCATE audit_events, notification_deliveries, reminders, invites, sessions, host_jobs,
          host_alerts, terminal_host_keys, household_members, users, households, server_hosts CASCADE
      ''');
      backend = FakeBackend();
      server = await shelf_io.serve((r) => throw StateError('x'), '127.0.0.1', 0);
      await serve(configWith());
      await AuthService(db, config).bootstrapIfEmpty(
          email: 'admin@home.test', password: 'admin-password-1', displayName: 'Admin',
          timezone: 'UTC', currency: 'INR');
      final login = await http.post(Uri.parse('$base/auth/login'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'email': 'admin@home.test', 'password': 'admin-password-1'}));
      admin = jsonDecode(login.body)['access_token'] as String;
      hid = ((jsonDecode(login.body)['memberships'] as List).first as Map)['id'] as String;
      final inv = await http.post(Uri.parse('$base/invites'),
          headers: {'content-type': 'application/json', 'authorization': 'Bearer $admin'},
          body: jsonEncode({'household_id': hid, 'email': 'sam@home.test', 'role': 'member'}));
      final acc = await http.post(Uri.parse('$base/invites/accept'),
          headers: {'content-type': 'application/json'},
          body: jsonEncode({'code': jsonDecode(inv.body)['code'], 'display_name': 'Sam', 'password': 'password-12345'}));
      member = jsonDecode(acc.body)['access_token'] as String;
    });

    setUp(() async {
      backend = FakeBackend();
      await db.query('TRUNCATE terminal_host_keys');
      await db.query('TRUNCATE audit_events');
      await db.query("UPDATE household_members SET role='admin' WHERE user_id=(SELECT id FROM users WHERE email='admin@home.test')");
      await serve(configWith());
      admin = await signIn('admin@home.test');
    });

    tearDownAll(() async {
      await server.close(force: true);
      await db.close();
    });

    test('tickets are for admins, and only when the terminal is on', () async {
      expect((await call('POST', '/server/terminal/tickets', token: member)).$1, 403);
      expect((await call('POST', '/server/terminal/tickets')).$1, 401);
      final ok = await call('POST', '/server/terminal/tickets', token: admin);
      expect((ok.$1, ok.$2['expires_in']), (200, 30));
      await serve(configWith(host: null));
      final off = await call('POST', '/server/terminal/tickets', token: admin);
      expect((off.$1, off.$2['code']), (503, 'terminal_disabled'));
      final sock = await http.get(Uri.parse('$base/server/terminal/socket?ticket=x'));
      expect(sock.statusCode, 503);
    });

    test('a ticket works once, and not after it expires', () async {
      expect((await http.get(Uri.parse('$base/server/terminal/socket?ticket=nope'))).statusCode, 401);
      expect((await http.get(Uri.parse('$base/server/terminal/socket'))).statusCode, 401);
      final t = await ticket();
      final first = await connect(t);
      await first.ch.sink.close();
      await expectLater(connect(t), throwsA(anything));

      await serve(configWith(), limits: const TerminalLimits(ticketLife: Duration(milliseconds: 100)));
      admin = await signIn('admin@home.test');
      final late = await ticket();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      await expectLater(connect(late), throwsA(anything));
    });

    test('login, data both ways, resize and exit', () async {
      final c = await connect();
      c.login();
      await c.until(() => c.json.any((m) => m['type'] == 'ready'));
      expect(backend.opened.single, {
        'host': 'host.test', 'port': 2222, 'user': 'sam', 'pass': 'secret-pass', 'cols': 100, 'rows': 30,
      });
      final shell = backend.shells.single;
      c.ch.sink.add(Uint8List.fromList(utf8.encode('ls\r')));
      c.ch.sink.add(jsonEncode({'type': 'resize', 'cols': 120, 'rows': 40}));
      c.ch.sink.add(jsonEncode({'type': 'resize', 'cols': 99999, 'rows': -3}));
      shell.out.add(utf8.encode('file.txt\r\n'));
      await c.until(() => c.got.any((m) => m is List<int>) && shell.sizes.length == 2);
      expect(utf8.decode(shell.written.single), 'ls\r');
      expect(shell.sizes, [(120, 40), (500, 1)]); // sizes are clamped to 1..500
      expect(utf8.decode(c.got.whereType<List<int>>().first), 'file.txt\r\n');

      shell.finished.complete();
      await c.until(() => c.closed);
      expect(c.json.last, {'type': 'exit', 'reason': 'ssh_closed'});
    });

    test('ready comes before the shell\'s first output', () async {
      backend.greeting = 'Welcome\r\nsam@host:~\$ ';
      try {
        final c = await connect();
        c.login();
        await c.until(() => c.got.any((m) => m is List<int>));
        final first = c.got.indexWhere((m) => m is String && jsonDecode(m)['type'] == 'ready');
        final data = c.got.indexWhere((m) => m is List<int>);
        expect(first, isNonNegative);
        expect(first, lessThan(data), reason: 'the app wipes the screen on ready');
        expect(utf8.decode(c.got.whereType<List<int>>().first), startsWith('Welcome'));
      } finally {
        backend.greeting = null;
      }
    });

    test('a wrong password is reported, and repeated tries are limited', () async {
      for (var i = 0; i < 15; i++) {
        final c = await connect();
        c.login(pass: 'wrong');
        await c.until(() => c.closed);
        expect(c.json.single['message'], 'Wrong username or password.');
        expect(c.json.single['code'], 'auth');
      }
      final c = await connect();
      c.login(pass: 'wrong');
      await c.until(() => c.closed);
      expect(c.json.single['reason'], 'rate_limited');
      expect(c.json.single['code'], 'rate_limited');
      expect(backend.opened.length, 15);
    });

    test('a changed host key is refused; the first one is remembered', () async {
      final a = await connect();
      a.login();
      await a.until(() => a.json.any((m) => m['type'] == 'ready'));
      await a.ch.sink.close();
      final stored = await db.query('SELECT target, fingerprint FROM terminal_host_keys');
      expect(stored.single, {'target': 'host.test:2222', 'fingerprint': 'SHA256:first'});

      backend.fingerprint = 'SHA256:other';
      final b = await connect();
      b.login();
      await b.until(() => b.closed);
      expect(b.json.single['message'], contains('key has changed'));
      expect(b.json.single['code'], 'host_key');
    });

    test('each person and the server as a whole have a session cap', () async {
      // One person: six sessions (tabs and panes), the seventh is refused.
      final open = <Client>[];
      for (var i = 0; i < TerminalHandler.maxPerUser; i++) {
        open.add(await connect());
      }
      await expectLater(connect(), throwsA(anything));
      // Closing one frees a place.
      await open.removeLast().ch.sink.close();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      open.add(await connect());
      for (final c in open) {
        await c.ch.sink.close();
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));

      // The server-wide cap is configurable.
      await serve(configWith(maxSessions: 2));
      admin = await signIn('admin@home.test');
      final a = await connect(), b = await connect();
      await expectLater(connect(), throwsA(anything));
      await a.ch.sink.close();
      await b.ch.sink.close();
    });

    test('unreachable server and bad first messages', () async {
      backend.fail = LoginFailure.unreachable;
      final a = await connect();
      a.login();
      await a.until(() => a.closed);
      expect(a.json.single['message'], contains('Could not reach'));
      expect(a.json.single['code'], 'unreachable');

      final b = await connect();
      b.ch.sink.add(Uint8List.fromList([1, 2, 3]));
      await b.until(() => b.closed);
      expect(b.json.single['reason'], 'bad_message');

      final c = await connect();
      c.login(user: '', pass: 'x');
      await c.until(() => c.closed);
      expect(c.json.single['reason'], 'bad_login');
      expect(backend.shells, isEmpty);
    });

    test('it is audited, and the password is never kept', () async {
      final c = await connect();
      c.login(pass: 'top-secret-value');
      await c.until(() => c.json.any((m) => m['type'] == 'ready'));
      await c.ch.sink.close();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final rows = await db.query(
          "SELECT action, payload::text AS p FROM audit_events WHERE entity='terminal' ORDER BY created_at");
      expect(rows.map((r) => r['action']), ['opened', 'closed']);
      expect(rows.map((r) => r['p']).join(), isNot(contains('top-secret-value')));
      expect(rows.first['p'], contains('"ssh_user"'));
      expect(rows.last['p'], contains('client'));
    });

    test('idle, maximum time and no login are cut off', () async {
      await serve(configWith(),
          limits: const TerminalLimits(loginWait: Duration(milliseconds: 300), idle: Duration(milliseconds: 600)));
      admin = await signIn('admin@home.test');
      final quiet = await connect();
      await quiet.until(() => quiet.closed);
      expect(quiet.json.single['reason'], 'login_timeout');

      final idle = await connect();
      idle.login();
      await idle.until(() => idle.closed);
      expect(idle.json.last['reason'], 'idle');
      expect(backend.shells.single.closed, isTrue);

      await serve(configWith(),
          limits: const TerminalLimits(idle: Duration(minutes: 5), maxSession: Duration(milliseconds: 600)));
      admin = await signIn('admin@home.test');
      final long = await connect();
      long.login();
      await long.until(() => long.json.any((m) => m['type'] == 'ready'));
      await long.until(() => long.closed);
      expect(long.json.last['reason'], 'max_time');
    });

    test('losing admin rights ends a session', () async {
      await serve(configWith(), limits: const TerminalLimits(adminRecheck: Duration(milliseconds: 200)));
      admin = await signIn('admin@home.test');
      final c = await connect();
      c.login();
      await c.until(() => c.json.any((m) => m['type'] == 'ready'));
      await db.query("UPDATE household_members SET role='member' WHERE user_id=(SELECT id FROM users WHERE email='admin@home.test')");
      await c.until(() => c.closed);
      expect(c.json.last['reason'], 'not_admin');
    });
  });
}
