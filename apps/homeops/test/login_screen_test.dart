import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/login_screen.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/theme.dart';
import 'package:homeops/src/update_check.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Future<void> _expandConnection(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Edit server URL'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('login screen lets the user set the server URL before login',
      (tester) async {
    String? savedUrl;
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (url) => savedUrl = url,
      ),
    ));
    await tester.pump();

    // Collapsed by default: URL field hidden, summary visible.
    expect(find.widgetWithText(TextField, 'HomeOps server URL'), findsNothing);
    expect(find.text('http://127.0.0.1:8080'), findsOneWidget);
    await _expandConnection(tester);

    final field =
        find.widgetWithText(TextField, 'HomeOps server URL');
    expect(field, findsOneWidget);
    await tester.enterText(field, 'http://192.168.1.50:18080/');
    await tester.ensureVisible(find.text('Save & reconnect'));
    await tester.tap(find.text('Save & reconnect'));
    await tester.pump();
    expect(savedUrl, 'http://192.168.1.50:18080');
  });

  testWidgets('invalid server URL is rejected in place', (tester) async {
    String? savedUrl;
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (url) => savedUrl = url,
      ),
    ));
    await tester.pump();
    await _expandConnection(tester);
    final field = find.widgetWithText(TextField, 'HomeOps server URL');
    await tester.enterText(field, 'not-a-url');
    await tester.ensureVisible(find.text('Save & reconnect'));
    await tester.tap(find.text('Save & reconnect'));
    await tester.pump();
    expect(savedUrl, isNull);
    expect(find.textContaining('valid http(s)'), findsWidgets);
  });

  testWidgets('logged-out update banner shows and opens the update flow',
      (tester) async {
    tester.view.physicalSize = const Size(390, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (_) {},
        appVersionOverride: '0.1.2',
        updateCheck: (_) async => const UpdateInfo(
          latestVersion: '9.9.9',
          tag: 'v9.9.9',
          htmlUrl: 'https://example.com/releases/v9.9.9',
          assets: [
            ReleaseAsset(
                name: 'homeops_9.9.9-1_amd64.deb',
                downloadUrl: 'https://example.com/homeops.deb',
                sizeBytes: 8000000),
          ],
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('v9.9.9 is available'), findsOneWidget);
    expect(find.text('Update now'), findsWidgets);
    await tester.ensureVisible(find.text('Update now').first);
    await tester.tap(find.text('Update now').first);
    await tester.pumpAndSettle();
    expect(find.text('Update to v9.9.9?'), findsOneWidget);
  });

  testWidgets('info sheet explains how to connect', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (_) {},
      ),
    ));
    await tester.pump();
    await tester.ensureVisible(find.byTooltip('How to connect'));
    await tester.tap(find.byTooltip('How to connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('How to connect to your HomeOps server'),
        findsOneWidget);
    expect(find.textContaining('Tailscale'), findsWidgets);
    expect(find.textContaining('port-forward'), findsWidgets);
  });

  testWidgets('test connection reports reachability inline', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (_) {},
        testConnection: (_) async => (true, 'Reachable — HomeOps 0.1.4'),
      ),
    ));
    await tester.pump();
    await _expandConnection(tester);
    await tester.ensureVisible(find.text('Test connection'));
    await tester.tap(find.text('Test connection'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Reachable — HomeOps 0.1.4'), findsOneWidget);
  });

  testWidgets('logo uses the brand blue from the original design', (tester) async {
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (_) {},
        updateCheck: (_) async => null,
      ),
    ));
    await tester.pump();
    final icon =
        tester.widget<Icon>(find.byIcon(Icons.home_work_outlined));
    expect(icon.color, kLink);
  });

  group('defaultTestConnection diagnostics', () {
    test('names a non-HomeOps web server answering on the port', () async {
      final client = MockClient((_) async => http.Response(
          '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 4.01//EN"><html><head><title>404 Not Found</title></head><body><h1>Not Found</h1><address>Apache/2.4.66 (Ubuntu) Server at 127.0.0.1 Port 8080</address></body></html>',
          404));
      final (ok, msg) =
          await defaultTestConnection('http://127.0.0.1:8080', client: client);
      expect(ok, isFalse);
      expect(msg, contains('Something else is answering on this port'));
      expect(msg, contains('HTTP_PORT'));
    });

    test('reports reachable with version for a real HomeOps /health', () async {
      final client = MockClient((_) async => http.Response(
          '{"status":"ok","db":"up","version":"0.1.8"}', 200));
      final (ok, msg) =
          await defaultTestConnection('http://127.0.0.1:18080', client: client);
      expect(ok, isTrue);
      expect(msg, contains('HomeOps 0.1.8'));
    });
  });

  testWidgets('manual Check for updates while logged out finds a new release',
      (tester) async {
    UpdateInfo? nextResult;
    final api = ApiClient(
      baseUrl: 'http://127.0.0.1:8080',
      tokenStore: MemoryTokenStore(),
    );
    await tester.pumpWidget(MaterialApp(
      home: LoginScreen(
        api: api,
        onLoggedIn: () {},
        onBaseUrlChanged: (_) {},
        appVersionOverride: '0.1.2',
        updateCheck: (_) async => nextResult,
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('HomeOps 0.1.2'), findsOneWidget);
    expect(find.textContaining('is available'), findsNothing);

    nextResult = const UpdateInfo(
      latestVersion: '9.9.9',
      tag: 'v9.9.9',
      htmlUrl: 'https://example.com/releases/v9.9.9',
      assets: [
        ReleaseAsset(
            name: 'homeops_9.9.9-1_amd64.deb',
            downloadUrl: 'https://example.com/homeops.deb',
            sizeBytes: 8000000),
      ],
    );
    await tester.ensureVisible(find.text('Check for updates'));
    await tester.tap(find.text('Check for updates'));
    await tester.pumpAndSettle();
    expect(find.textContaining('v9.9.9 is available'), findsOneWidget);
    expect(find.text('Update now'), findsWidgets);
  });
}
