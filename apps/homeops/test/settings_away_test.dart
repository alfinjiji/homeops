import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/settings_screen.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models.dart';

class _Api extends ApiClient {
  final String tailnet;
  final bool unreachable;
  _Api(this.tailnet, {this.unreachable = false})
      : super(baseUrl: 'http://192.168.29.222:8080', tokenStore: MemoryTokenStore());

  @override
  Future<Household> getHousehold() async => const Household(
      id: 'h', name: 'Home', timezone: 'UTC', defaultCurrency: 'INR');

  @override
  Future<List<Member>> getMembers() async => const [];

  @override
  Future<({String lanUrl, String tailnetHost})> getConnectionInfo() async {
    if (unreachable) throw Exception("offline");
    return (lanUrl: '', tailnetHost: tailnet);
  }
}

Future<void> _open(WidgetTester t, ApiClient api, {String? away, List<String>? saved}) async {
  t.view.physicalSize = const Size(1000, 2400);
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  await t.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SettingsScreen(
        api: api,
        onLogout: () {},
        onBaseUrlChanged: (_) {},
        awayUrl: away,
        onAwayUrlChanged: (u) => saved?.add(u),
      ),
    ),
  ));
  await t.pumpAndSettle();
}

String _field(WidgetTester t) =>
    t.widget<TextField>(find.byKey(const ValueKey('away-url'))).controller!.text;

void main() {
  testWidgets('away address is prefilled with the server’s tailnet name', (t) async {
    final saved = <String>[];
    await _open(t, _Api('homelab-01.tail9b8991.ts.net'), saved: saved);
    expect(_field(t), 'https://homelab-01.tail9b8991.ts.net');
    expect(find.textContaining('Filled in from your server'), findsOneWidget);
    expect(saved, isEmpty, reason: 'nothing is saved until the user taps Save');
    await t.ensureVisible(find.byKey(const ValueKey('save-away')));
    await t.tap(find.byKey(const ValueKey('save-away')));
    expect(saved, ['https://homelab-01.tail9b8991.ts.net']);
  });

  testWidgets('a saved address is never replaced by the suggestion', (t) async {
    await _open(t, _Api('homelab-01.tail9b8991.ts.net'), away: 'https://mine.example');
    expect(_field(t), 'https://mine.example');
  });

  testWidgets('no tailnet, placeholder or unreachable server leaves it empty', (t) async {
    await _open(t, _Api(''));
    expect(_field(t), '');
    await _open(t, _Api('homelab-01.<your-tailnet>.ts.net'));
    expect(_field(t), '');
    await _open(t, _Api('x', unreachable: true));
    expect(_field(t), '');
  });
}
