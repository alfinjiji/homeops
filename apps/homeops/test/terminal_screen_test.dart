import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/terminal_screen.dart';
import 'package:homeops/src/api_client.dart';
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
  Future<void> close([int? closeCode, String? closeReason]) async => s.closed = true;
  @override
  Future<void> get done => Completer<void>().future;
}

class FakeSocket extends StreamChannelMixin<dynamic> implements WebSocketChannel {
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

  Map<String, dynamic> get login => jsonDecode(sent.whereType<String>().first) as Map<String, dynamic>;
  void say(Map<String, Object?> m) => incoming.add(jsonEncode(m));
}

class FakeTerminalApi extends ApiClient {
  FakeTerminalApi({this.baseUrlOverride = 'https://home.example'})
      : super(baseUrl: baseUrlOverride, tokenStore: MemoryTokenStore());
  final String baseUrlOverride;
  final socket = FakeSocket();
  Object? ticketError;
  var tickets = 0;

  @override
  Future<String> createTerminalTicket() async {
    tickets++;
    if (ticketError != null) throw ticketError!;
    return 't-$tickets';
  }

  @override
  WebSocketChannel openTerminalSocket(String ticket) => socket;
}

Future<void> _open(WidgetTester tester, FakeTerminalApi api, {double width = 390}) async {
  tester.view.physicalSize = Size(width, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(Brightness.light),
    home: TerminalScreen(api: api),
  ));
  await tester.pumpAndSettle();
}

Future<void> _signIn(WidgetTester tester, FakeTerminalApi api) async {
  await tester.enterText(find.widgetWithText(TextField, 'Username'), 'sam');
  await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw-12345');
  await tester.tap(find.text('Connect'));
  await tester.pump();
  await tester.pump();
}

String _screen(WidgetTester tester) {
  final t = tester.widget<TerminalView>(find.byType(TerminalView)).terminal;
  return [for (var i = 0; i < t.buffer.lines.length; i++) t.buffer.lines[i].toString()].join('\n');
}

void main() {
  testWidgets('login, output, keys and the end of the session', (tester) async {
    final api = FakeTerminalApi();
    await _open(tester, api);
    expect(find.text('Sign in to the server'), findsOneWidget);
    expect(find.textContaining('not encrypted'), findsNothing);
    await _signIn(tester, api);
    expect(api.tickets, 1);
    expect(api.socket.login['username'], 'sam');
    expect(api.socket.login['password'], 'pw-12345');
    expect(api.socket.login['type'], 'login');

    api.socket.say({'type': 'ready'});
    await tester.pumpAndSettle();
    expect(find.text('Connected'), findsOneWidget);
    expect(find.widgetWithText(TextField, 'Password'), findsNothing);

    // Output arrives in pieces, even in the middle of a character.
    final bytes = utf8.encode('héllo\r\n');
    api.socket.incoming.add(bytes.sublist(0, 2));
    api.socket.incoming.add(bytes.sublist(2));
    await tester.pump();
    expect(_screen(tester), contains('héllo'));

    api.socket.sent.clear();
    await tester.tap(find.text('Esc'));
    await tester.tap(find.text('Tab'));
    await tester.ensureVisible(find.text('|')); // the key row scrolls sideways
    await tester.tap(find.text('|'));
    await tester.ensureVisible(find.text('Ctrl'));
    await tester.tap(find.text('Ctrl'));
    await tester.pump();
    tester.widget<TerminalView>(find.byType(TerminalView)).terminal.onOutput!('c');
    final sent = [for (final m in api.socket.sent) if (m is List<int>) utf8.decode(m)];
    expect(sent, ['\x1b', '\t', '|', '\x03']);

    api.socket.say({'type': 'exit', 'reason': 'idle'});
    await tester.pumpAndSettle();
    expect(find.text('Session ended'), findsOneWidget);
    expect(find.textContaining('without input'), findsOneWidget);
    expect(api.socket.closed, isTrue);
    await tester.tap(find.text('Reconnect'));
    await tester.pumpAndSettle();
    expect(find.text('Sign in to the server'), findsOneWidget);
  });

  testWidgets('a wrong login returns to the form with the reason', (tester) async {
    final api = FakeTerminalApi();
    await _open(tester, api);
    await _signIn(tester, api);
    api.socket.say({'type': 'error', 'reason': 'login_failed', 'message': 'Wrong username or password.'});
    await tester.pumpAndSettle();
    expect(find.text('Wrong username or password.'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
  });

  testWidgets('an empty form is not sent', (tester) async {
    final api = FakeTerminalApi();
    await _open(tester, api);
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
    expect(find.text('Enter the username and password.'), findsOneWidget);
    expect(api.tickets, 0);
  });

  testWidgets('a plain http address is flagged', (tester) async {
    await _open(tester, FakeTerminalApi(baseUrlOverride: 'http://192.0.2.5:8080'));
    expect(find.textContaining('not encrypted'), findsOneWidget);
  });

  testWidgets('a turned-off terminal says how to enable it', (tester) async {
    final api = FakeTerminalApi()
      ..ticketError = const ApiException(503, 'terminal_disabled', 'off');
    await _open(tester, api);
    await _signIn(tester, api);
    await tester.pumpAndSettle();
    expect(find.text('Terminal is turned off'), findsOneWidget);
    expect(find.textContaining('TERMINAL_SSH_HOST'), findsOneWidget);
  });

  testWidgets('the form fits a 320 px phone', (tester) async {
    await _open(tester, FakeTerminalApi(baseUrlOverride: 'http://192.0.2.5'), width: 320);
    expect(tester.takeException(), isNull);
  });
}
