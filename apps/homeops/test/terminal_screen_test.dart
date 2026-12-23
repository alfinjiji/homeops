import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/terminal/pane_session.dart';
import 'package:homeops/features/terminal/workspace.dart';
import 'package:homeops/features/terminal/pane_view.dart';
import 'package:homeops/features/terminal_screen.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/terminal_login_store.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:xterm/xterm.dart';

class _Sink implements WebSocketSink {
  final FakeSocket s;
  _Sink(this.s);
  @override
  void add(Object? data) => s.sent.add(data);
  @override
  void addError(Object error, [StackTrace? stackTrace]) {}
  @override
  Future<void> addStream(Stream<dynamic> stream) async {}
  @override
  Future<void> close([int? closeCode, String? closeReason]) async =>
      s.closed = true;
  @override
  Future<void> get done => Completer<void>().future;
}

class FakeSocket extends StreamChannelMixin<dynamic>
    implements WebSocketChannel {
  final incoming = StreamController<dynamic>();
  final sent = <Object?>[];
  var closed = false;
  @override
  late final WebSocketSink sink = _Sink(this);
  @override
  Stream<dynamic> get stream => incoming.stream;
  @override
  Future<void> get ready => Future.value();
  @override
  String? get protocol => null;
  @override
  int? get closeCode => null;
  @override
  String? get closeReason => null;

  Map<String, dynamic> get login => jsonDecode(
    sent.whereType<String>().firstWhere((m) => m.contains('"login"')),
  ) as Map<String, dynamic>;
  bool get loggedIn =>
      sent.whereType<String>().any((m) => m.contains('"login"'));
  List<String> get typed => [
    for (final m in sent)
      if (m is List<int>) utf8.decode(m),
  ];
  void say(Map<String, Object?> m) => incoming.add(jsonEncode(m));
  void ready_() => say({'type': 'ready'});
}

/// Hands out one socket per terminal opened, like the real API does.
class FakeTerminalApi extends ApiClient {
  FakeTerminalApi({
    String address = 'https://home.example',
    TerminalLoginStore? logins,
  }) : super(
         baseUrl: address,
         tokenStore: MemoryTokenStore(),
         terminalLogins:
             logins ??
             TerminalLoginStore(
               store: MemorySecretStore(),
               canSavePassword: true,
             ),
       );
  final sockets = <FakeSocket>[];
  Object? ticketError;
  var tickets = 0;

  @override
  Future<String> createTerminalTicket() async {
    tickets++;
    if (ticketError != null) throw ticketError!;
    return 't-$tickets';
  }

  @override
  WebSocketChannel openTerminalSocket(String ticket) {
    final s = FakeSocket();
    sockets.add(s);
    return s;
  }
}

Future<void> _pump(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<void> _open(
  WidgetTester tester,
  FakeTerminalApi api, {
  double width = 390,
  double height = 844,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildHomeOpsTheme(Brightness.light),
      home: TerminalScreen(api: api),
    ),
  );
  await _pump(tester);
}

Future<void> _signIn(
  WidgetTester tester, {
  bool remember = false,
  String pass = 'pw-12345',
}) async {
  await tester.enterText(find.widgetWithText(TextField, 'Username'), 'sam');
  await tester.enterText(find.widgetWithText(TextField, 'Password'), pass);
  if (remember) {
    await tester.tap(find.text('Remember password on this device'));
    await tester.pump();
  }
  await tester.tap(find.text('Connect'));
  await _pump(tester);
}

/// Signs in and makes the first shell live.
Future<void> _live(
  WidgetTester tester,
  FakeTerminalApi api, {
  bool remember = false,
}) async {
  await _signIn(tester, remember: remember);
  api.sockets.first.ready_();
  await _pump(tester);
}

String _text(Terminal t) => [
  for (var i = 0; i < t.buffer.lines.length; i++) t.buffer.lines[i].toString(),
].join('\n');

List<Terminal> _terminals(WidgetTester tester) => tester
    .widgetList<TerminalView>(find.byType(TerminalView))
    .map((v) => v.terminal)
    .toList();

TerminalWorkspace _workspace(WidgetTester tester) {
  return tester
      .state<TerminalScreenState>(find.byType(TerminalScreen))
      .workspace;
}

Future<void> _key(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool ctrl = false,
  bool shift = false,
  bool alt = false,
}) async {
  if (ctrl) await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  if (alt) await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
  await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  if (alt) await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  if (ctrl) await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await _pump(tester);
}

void main() {
  group('signing in and one shell', () {
    testWidgets('login, output, keys and the end of the session', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api);
      expect(find.text('Sign in to the server'), findsOneWidget);
      expect(find.textContaining('not encrypted'), findsNothing);
      await _signIn(tester);
      expect(api.tickets, 1);
      final s = api.sockets.single;
      expect(
        (s.login['username'], s.login['password'], s.login['type']),
        ('sam', 'pw-12345', 'login'),
      );

      s.ready_();
      await _pump(tester);
      expect(find.widgetWithText(TextField, 'Password'), findsNothing);
      expect(find.byType(TerminalView), findsOneWidget);

      // Output arrives in pieces, even in the middle of a character.
      final bytes = utf8.encode('héllo\r\n');
      s.incoming.add(bytes.sublist(0, 2));
      s.incoming.add(bytes.sublist(2));
      await tester.pump();
      expect(_text(_terminals(tester).single), contains('héllo'));

      s.sent.clear();
      await tester.tap(find.text('Esc'));
      await tester.tap(find.text('Tab'));
      await tester.ensureVisible(find.text('|'));
      await tester.tap(find.text('|'));
      await tester.ensureVisible(find.text('Ctrl'));
      await tester.tap(find.text('Ctrl'));
      await tester.pump();
      _terminals(tester).single.onOutput!('c');
      expect(s.typed, ['\x1b', '\t', '|', '\x03']);

      s.say({'type': 'exit', 'reason': 'idle'});
      await _pump(tester);
      expect(find.textContaining('Session ended'), findsOneWidget);
      expect(find.textContaining('without input'), findsOneWidget);
      expect(s.closed, isTrue);

      // Reconnect opens a new socket with the same login, without asking again.
      await tester.tap(find.text('Reconnect'));
      await _pump(tester);
      expect(api.sockets.length, 2);
      expect(api.sockets.last.login['password'], 'pw-12345');
    });

    testWidgets('the size is sent once the shell is ready', (tester) async {
      final api = FakeTerminalApi();
      await _open(tester, api);
      await _signIn(tester);
      api.sockets.single.sent.clear();
      api.sockets.single.ready_();
      await _pump(tester);
      expect(
        api.sockets.single.sent.whereType<String>().any(
          (m) => m.contains('"resize"'),
        ),
        isTrue,
      );
    });

    testWidgets('a wrong login returns to the form with the reason', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api);
      await _signIn(tester);
      api.sockets.single.say({
        'type': 'error',
        'reason': 'login_failed',
        'code': 'auth',
        'message': 'Wrong username or password.',
      });
      await _pump(tester);
      expect(find.text('Wrong username or password.'), findsOneWidget);
      expect(find.text('Connect'), findsOneWidget);
      expect(find.byType(TerminalView), findsNothing);
    });

    testWidgets('an empty form is not sent', (tester) async {
      final api = FakeTerminalApi();
      await _open(tester, api);
      await tester.tap(find.text('Connect'));
      await _pump(tester);
      expect(find.text('Enter the username and password.'), findsOneWidget);
      expect(api.tickets, 0);
    });

    testWidgets('a plain http address is flagged', (tester) async {
      await _open(tester, FakeTerminalApi(address: 'http://192.0.2.5:8080'));
      expect(find.textContaining('not encrypted'), findsOneWidget);
    });

    testWidgets('a turned-off terminal says how to enable it', (tester) async {
      final api = FakeTerminalApi()
        ..ticketError = const ApiException(503, 'terminal_disabled', 'off');
      await _open(tester, api);
      await _signIn(tester);
      expect(find.text('Terminal is turned off'), findsOneWidget);
      expect(find.textContaining('TERMINAL_SSH_HOST'), findsOneWidget);
    });
  });

  group('tabs and split panes', () {
    testWidgets('output that arrives before "ready" is kept, and the prompt stays on top', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _signIn(tester);
      final s = api.sockets.single;
      // An older server forwards the shell's greeting ahead of "ready".
      s.incoming.add(utf8.encode('Last login: today\r\nsam@host:~\$ '));
      await tester.pump();
      s.ready_();
      await _pump(tester);
      final t = _terminals(tester).single;
      expect(_text(t), contains('Last login: today'));
      expect(t.buffer.cursorY, 1, reason: 'the cursor follows the text, not the screen bottom');

    });

    testWidgets('a new shell puts its prompt on the first row', (tester) async {
      final fresh = FakeTerminalApi();
      await _open(tester, fresh, width: 1100, height: 700);
      await _signIn(tester);
      final s2 = fresh.sockets.single;
      s2.ready_();
      s2.incoming.add(utf8.encode('sam@host:~\$ '));
      await _pump(tester);
      expect(_terminals(tester).single.buffer.cursorY, 0);
    });

    testWidgets('each pane has a title bar: the shell\'s title, its size and close', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      // One pane on a wide screen: a title, but no close (the tab has that).
      expect(find.byType(PaneTitleBar), findsOneWidget);
      expect(find.byTooltip('Close pane (Ctrl+Shift+W)'), findsNothing);

      api.sockets.first.incoming.add(utf8.encode('\x1b]0;sam@host: ~/projects\x07'));
      await _pump(tester);
      expect(find.text('sam@host: ~/projects'), findsWidgets);

      await _key(tester, LogicalKeyboardKey.keyE, ctrl: true, shift: true);
      api.sockets[1].ready_();
      await _pump(tester);
      expect(find.byType(PaneTitleBar), findsNWidgets(2));
      expect(find.byTooltip('Close pane (Ctrl+Shift+W)'), findsNWidgets(2));
      expect(find.textContaining('sam · shell 2'), findsOneWidget);
      // The size of each pane, in characters.
      final ws = _workspace(tester);
      for (final p in ws.tab!.panes) {
        expect(p.size.value, (p.terminal.viewWidth, p.terminal.viewHeight));
        expect(find.text('${p.size.value.$1}×${p.size.value.$2}'), findsWidgets);
      }
      // The focused pane is the one with the accent line on top.
      Color? top(int i) {
        final box = tester.widget<Container>(find.descendant(
            of: find.byType(PaneTitleBar).at(i), matching: find.byType(Container)).first);
        return ((box.decoration as BoxDecoration).border as Border).top.color;
      }
      final focusedIndex = ws.tab!.panes.toList().indexOf(ws.focused!);
      expect(top(focusedIndex), isNot(Colors.transparent));
      expect(top(1 - focusedIndex), Colors.transparent);

      await tester.tap(find.byTooltip('Close pane (Ctrl+Shift+W)').at(1));
      await _pump(tester);
      expect(find.byType(PaneTitleBar), findsOneWidget);
    });

    testWidgets('a phone with one pane keeps the room: no title bar', (tester) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 390, height: 800);
      await _live(tester, api);
      expect(find.byType(PaneTitleBar), findsNothing);
    });

    testWidgets(
      'a new tab and a split reuse the login and stay within the limit',
      (tester) async {
        final api = FakeTerminalApi();
        await _open(tester, api, width: 1100, height: 700);
        await _live(tester, api);

        await _key(tester, LogicalKeyboardKey.keyT, ctrl: true, shift: true);
        expect(api.sockets.length, 2);
        expect(api.sockets[1].login['password'], 'pw-12345'); // not asked again
        expect(api.sockets[1].login['username'], 'sam');
        api.sockets[1].ready_();
        await _pump(tester);
        expect(_workspace(tester).tabs.length, 2);

        // Side by side in the active tab.
        await _key(tester, LogicalKeyboardKey.keyE, ctrl: true, shift: true);
        expect(api.sockets.length, 3);
        api.sockets[2].ready_();
        await _pump(tester);
        expect(_workspace(tester).tab!.panes.length, 2);
        expect(_workspace(tester).paneCount, 3);

        // Up to six terminals in all; then the buttons say no.
        for (var i = 0; i < 3; i++) {
          await _key(tester, LogicalKeyboardKey.keyT, ctrl: true, shift: true);
        }
        expect(api.sockets.length, 6);
        expect(_workspace(tester).canAddPane, isFalse);
        await _key(tester, LogicalKeyboardKey.keyT, ctrl: true, shift: true);
        expect(api.sockets.length, 6);
        expect(find.textContaining('up to 6 terminals'), findsOneWidget);
      },
    );

    testWidgets('switching tabs and moving between panes by keyboard', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      await _key(tester, LogicalKeyboardKey.keyT, ctrl: true, shift: true);
      api.sockets[1].ready_();
      await _pump(tester);
      final ws = _workspace(tester);
      expect(ws.active, 1);
      await _key(tester, LogicalKeyboardKey.pageUp, ctrl: true);
      expect(ws.active, 0);
      await _key(tester, LogicalKeyboardKey.pageDown, ctrl: true);
      expect(ws.active, 1);

      await _key(tester, LogicalKeyboardKey.keyO, ctrl: true, shift: true);
      api.sockets[2].ready_();
      await _pump(tester);
      final second = ws.focused;
      await _key(tester, LogicalKeyboardKey.arrowUp, alt: true);
      expect(ws.focused, isNot(same(second)));
    });

    testWidgets('closing the last pane of the last tab goes back to the form', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      await _key(tester, LogicalKeyboardKey.keyW, ctrl: true, shift: true);
      expect(api.sockets.single.closed, isTrue);
      expect(find.text('Sign in to the server'), findsOneWidget);
      // The password was dropped with the last tab.
      expect(find.widgetWithText(TextField, 'Password'), findsOneWidget);
    });

    testWidgets('a pane that cannot open shows why and can try again', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      await _key(tester, LogicalKeyboardKey.keyE, ctrl: true, shift: true);
      api.sockets[1].say({
        'type': 'error',
        'reason': 'login_failed',
        'code': 'unreachable',
        'message': 'Could not reach the server’s SSH service.',
      });
      await _pump(tester);
      expect(find.textContaining('Could not reach'), findsOneWidget);
      await tester.tap(find.text('Try again'));
      await _pump(tester);
      expect(api.sockets.length, 3);
    });

    testWidgets('a refused password stops the other logins and asks once', (
      tester,
    ) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api, remember: true);
      expect(
        (await store.readLogin('https://home.example'))?.password,
        'pw-12345',
      );

      // Two more panes start; the first is refused as "wrong password".
      await _key(tester, LogicalKeyboardKey.keyE, ctrl: true, shift: true);
      await _key(tester, LogicalKeyboardKey.keyT, ctrl: true, shift: true);
      expect(api.sockets.length, 3);
      api.sockets[1].say({
        'type': 'error',
        'reason': 'login_failed',
        'code': 'auth',
        'message': 'Wrong username or password.',
      });
      await _pump(tester);
      expect(find.text('Sign in again'), findsOneWidget);
      expect(
        api.sockets[2].closed,
        isTrue,
      ); // not left trying the same password
      expect((await store.readLogin('https://home.example'))?.username, 'sam');
      expect((await store.readLogin('https://home.example'))?.password, isNull);

      await tester.enterText(
        find.widgetWithText(TextField, 'Password'),
        'new-pass',
      );
      await tester.tap(find.text('Connect'));
      await _pump(tester);
      expect(api.sockets.length, 5); // both failed panes reconnect
      expect(api.sockets.last.login['password'], 'new-pass');
    });

    testWidgets('the layout fits a 320 px phone', (tester) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 320);
      await _live(tester, api);
      await tester.tap(find.byTooltip('New tab (Ctrl+Shift+T)'));
      await _pump(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('Copy'), findsOneWidget); // the keys bar
    });

    testWidgets('splits fit a wide window', (tester) async {
      final wide = FakeTerminalApi();
      await _open(tester, wide, width: 1400, height: 800);
      await _live(tester, wide);
      await _key(tester, LogicalKeyboardKey.keyE, ctrl: true, shift: true);
      await _key(tester, LogicalKeyboardKey.keyO, ctrl: true, shift: true);
      expect(tester.takeException(), isNull);
      expect(find.text('Copy'), findsNothing); // no keys bar on a wide screen
    });
  });

  group('copy, find and zoom', () {
    testWidgets('find highlights matches and steps through them', (
      tester,
    ) async {
      final api = FakeTerminalApi();
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      api.sockets.single.incoming.add(
        utf8.encode('alpha\r\nbeta\r\nalpha again\r\n'),
      );
      await _pump(tester);
      await _key(tester, LogicalKeyboardKey.keyF, ctrl: true, shift: true);
      await tester.enterText(find.widgetWithText(TextField, '').last, 'alpha');
      await _pump(tester);
      expect(find.text('2 of 2'), findsOneWidget);
      await tester.tap(find.byTooltip('Previous'));
      await _pump(tester);
      expect(find.text('1 of 2'), findsOneWidget);
      await tester.enterText(find.byType(TextField).last, 'nothing here');
      await _pump(tester);
      expect(find.text('No matches'), findsOneWidget);
      await tester.tap(find.byTooltip('Close'));
      await _pump(tester);
      expect(find.text('No matches'), findsNothing);
    });

    testWidgets('zoom changes the size, is limited, and is remembered', (
      tester,
    ) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      final ws = _workspace(tester);
      expect(ws.fontSize, 14);
      await _key(tester, LogicalKeyboardKey.equal, ctrl: true);
      expect(ws.fontSize, 15);
      await _key(tester, LogicalKeyboardKey.minus, ctrl: true);
      await _key(tester, LogicalKeyboardKey.minus, ctrl: true);
      expect(ws.fontSize, 13);
      expect(await store.readFontSize(), 13);
      await _key(tester, LogicalKeyboardKey.digit0, ctrl: true);
      expect(ws.fontSize, 14);
      for (var i = 0; i < 40; i++) {
        ws.zoom(1);
      }
      expect(ws.fontSize, TerminalWorkspace.maxFont);
    });

    testWidgets('the terminal uses the bundled font', (tester) async {
      final api = FakeTerminalApi();
      await _open(tester, api);
      await _live(tester, api);
      final view = tester.widget<TerminalView>(find.byType(TerminalView));
      expect(view.textStyle.fontFamily, 'JetBrainsMono');
    });
  });

  group('a remembered login', () {
    testWidgets('the username is remembered, the password only if asked', (
      tester,
    ) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api);
      await _live(tester, api);
      final saved = await store.readLogin('https://home.example');
      expect((saved?.username, saved?.password), ('sam', null));
    });

    testWidgets('with Remember on, the next visit connects in one tap', (
      tester,
    ) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      await store.saveLogin(
        'https://home.example',
        'sam',
        password: 'kept-pass',
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api);
      expect(
        find.widgetWithText(FilledButton, 'Connect as sam'),
        findsOneWidget,
      );
      await tester.tap(find.text('Connect as sam'));
      await _pump(tester);
      expect(api.sockets.single.login['password'], 'kept-pass');
      expect(api.sockets.single.login['username'], 'sam');
    });

    testWidgets('a saved password is not used on an unencrypted address', (
      tester,
    ) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      await store.saveLogin(
        'http://192.0.2.5:8080',
        'sam',
        password: 'kept-pass',
      );
      final api = FakeTerminalApi(
        address: 'http://192.0.2.5:8080',
        logins: store,
      );
      await _open(tester, api);
      expect(find.text('Connect as sam'), findsNothing);
      await tester.tap(find.text('Connect'));
      await _pump(tester);
      expect(
        api.tickets,
        0,
      ); // the password field was empty, so nothing was sent
      expect(find.text('Enter the username and password.'), findsOneWidget);
    });

    testWidgets('on the web build there is no remember option', (tester) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: false,
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api);
      expect(find.text('Remember password on this device'), findsNothing);
      await _signIn(tester);
      api.sockets.single.ready_();
      await _pump(tester);
      expect((await store.readLogin('https://home.example'))?.password, isNull);
    });

    testWidgets('forget removes the saved login', (tester) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      await store.saveLogin(
        'https://home.example',
        'sam',
        password: 'kept-pass',
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api);
      await tester.tap(find.text('Forget saved login'));
      await _pump(tester);
      expect(await store.readLogin('https://home.example'), isNull);
      expect(find.text('Connect as sam'), findsNothing);
    });

    testWidgets('the last layout can be reopened', (tester) async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      await store.saveLayout(
        'https://home.example',
        jsonEncode({
          'v': 1,
          'active': 0,
          'tabs': [
            {'p': 1},
            {
              'axis': 'h',
              'ratio': 0.4,
              'a': {'p': 1},
              'b': {'p': 1},
            },
          ],
        }),
      );
      final api = FakeTerminalApi(logins: store);
      await _open(tester, api, width: 1100, height: 700);
      await _live(tester, api);
      expect(
        find.textContaining('Reopen your last layout (3 terminals)'),
        findsOneWidget,
      );
      await tester.tap(find.text('Reopen'));
      await _pump(tester);
      final ws = _workspace(tester);
      expect(ws.tabs.length, 2);
      expect(ws.paneCount, 3);
      expect(api.sockets.length, 3); // the live one was reused, two were opened
      expect((ws.tabs[1].root as SplitNode).ratio, closeTo(0.4, 0.001));
    });
  });

  group('the saved login store', () {
    test('keeps a password per server, and only where allowed', () async {
      final mem = MemorySecretStore();
      final store = TerminalLoginStore(store: mem, canSavePassword: true);
      await store.saveLogin('https://a', 'sam', password: 'one');
      await store.saveLogin('https://b', 'kim');
      expect((await store.readLogin('https://a'))?.password, 'one');
      expect((await store.readLogin('https://b'))?.password, isNull);

      final web = TerminalLoginStore(store: mem, canSavePassword: false);
      expect(
        (await web.readLogin('https://a'))?.password,
        isNull,
      ); // never read back
      await web.saveLogin('https://c', 'kim', password: 'nope');
      expect(mem.values.values.any((v) => v.contains('nope')), isFalse);
    });

    test(
      'forgetting the password keeps the username; forgetAll clears everything',
      () async {
        final store = TerminalLoginStore(
          store: MemorySecretStore(),
          canSavePassword: true,
        );
        await store.saveLogin('https://a', 'sam', password: 'one');
        await store.saveFontSize(16);
        await store.saveLayout('https://a', '{}');
        await store.forgetPassword('https://a');
        final left = await store.readLogin('https://a');
        expect((left?.username, left?.password), ('sam', null));
        await store.forgetAll();
        expect(await store.readLogin('https://a'), isNull);
        expect(await store.readFontSize(), isNull);
        expect(await store.readLayout('https://a'), isNull);
      },
    );

    test('a broken keyring acts as nothing saved', () async {
      final store = TerminalLoginStore(
        store: _BrokenStore(),
        canSavePassword: true,
      );
      expect(await store.readLogin('https://a'), isNull);
      expect(await store.saveLogin('https://a', 'sam', password: 'x'), isFalse);
      await store.forgetAll(); // no exception
    });

    test('signing out forgets the terminal login', () async {
      final store = TerminalLoginStore(
        store: MemorySecretStore(),
        canSavePassword: true,
      );
      await store.saveLogin(
        'https://home.example',
        'sam',
        password: 'kept-pass',
      );
      final api = FakeTerminalApi(logins: store);
      await api.logout();
      expect(await store.readLogin('https://home.example'), isNull);
    });

    test('layout shapes are counted, and bad ones are zero', () {
      expect(TerminalWorkspace.layoutPaneCount('not json'), 0);
      expect(TerminalWorkspace.layoutPaneCount('{"tabs":"x"}'), 0);
      expect(
        TerminalWorkspace.layoutPaneCount(
          '{"tabs":[{"p":1},{"axis":"v","a":{"p":1},"b":{"p":1}}]}',
        ),
        3,
      );
    });
  });

  testWidgets('pane states are visible on the tab', (tester) async {
    final api = FakeTerminalApi();
    await _open(tester, api);
    await _live(tester, api);
    final pane = _workspace(tester).focused!;
    expect(pane.state, PaneState.live);
  });
}

class _BrokenStore implements SecretStore {
  @override
  Future<String?> read(String key) => throw StateError('locked');
  @override
  Future<void> write(String key, String value) => throw StateError('locked');
  @override
  Future<void> delete(String key) => throw StateError('locked');
  @override
  Future<List<String>> keys() => throw StateError('locked');
}
