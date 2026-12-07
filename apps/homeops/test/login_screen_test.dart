import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/login_screen.dart';
import 'package:homeops/src/api_client.dart';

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

    final field =
        find.widgetWithText(TextField, 'HomeOps server URL');
    expect(field, findsOneWidget);
    await tester.enterText(field, 'http://192.168.1.50:18080/');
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
    final field = find.widgetWithText(TextField, 'HomeOps server URL');
    await tester.enterText(field, 'not-a-url');
    await tester.tap(find.text('Save & reconnect'));
    await tester.pump();
    expect(savedUrl, isNull);
    expect(find.textContaining('valid http(s)'), findsWidgets);
  });
}
