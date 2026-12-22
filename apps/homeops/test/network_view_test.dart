import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/network_view.dart';
import 'package:homeops/features/server_common.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models_system.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';

NetworkInfo _info({
  String state = 'Running',
  bool online = true,
  List<TailnetDevice>? devices,
  DateTime? keyExpiry,
  List<String> health = const [],
  DateTime? offlineSince,
}) =>
    NetworkInfo(
      installed: true,
      updatedAt: DateTime.now(),
      state: state,
      server: TailnetServer(
        name: 'homelab-01',
        dnsName: 'homelab-01.tail1234.ts.net',
        ips: const ['100.64.0.1', 'fd7a::1'],
        online: online,
        os: 'linux',
        version: '1.78.1',
        tailnet: 'me@example.com',
        keyExpiry: keyExpiry,
        https: true,
        magicDns: true,
        health: health,
        offlineSince: offlineSince,
      ),
      lanUrl: 'http://homelab.local:8080',
      deviceCount: 2,
      devicesOnline: 1,
      devices: devices,
    );

const _devices = [
  TailnetDevice(
      name: 'pixel', os: 'android', ips: ['100.64.0.7'], connection: 'direct', online: true),
  TailnetDevice(name: 'old-phone', os: 'ios', ips: ['100.64.0.9'], connection: 'offline'),
];

class _Api extends ApiClient {
  NetworkInfo info;
  _Api(this.info, {String role = 'admin'})
      : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore()) {
    userRole = role;
  }
  @override
  Future<NetworkInfo> getNetwork() async => info;
}

Future<void> _show(WidgetTester tester, _Api api, {double width = 390}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(Brightness.light),
    home: Scaffold(body: NetworkView(api: api)),
  ));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('online: shows the server address, status and paired devices', (tester) async {
    await _show(tester, _Api(_info(devices: _devices)));
    expect(find.text('Reachable away from home'), findsOneWidget);
    expect(find.text('Online'), findsWidgets);
    expect(find.textContaining('100.64.0.1'), findsOneWidget);
    expect(find.text('homelab-01.tail1234.ts.net'), findsOneWidget);
    expect(find.text('Paired devices · 1 of 2 online'), findsOneWidget);
    expect(find.text('pixel'), findsOneWidget);
    expect(find.textContaining('Direct'), findsOneWidget);
    expect(find.text('old-phone'), findsOneWidget);
    expect(find.textContaining('Not seen yet'), findsOneWidget);
    expect(find.text('Does not expire'), findsOneWidget);
  });

  testWidgets('wide screens put the devices beside the server', (tester) async {
    await _show(tester, _Api(_info(devices: _devices)), width: 1000);
    final server = tester.getTopLeft(find.text('This server'));
    final devices = tester.getTopLeft(find.text('Paired devices · 1 of 2 online'));
    expect(devices.dx, greaterThan(server.dx + 200));
  });

  testWidgets('members see how many devices, not which', (tester) async {
    await _show(tester, _Api(_info(), role: 'member'));
    expect(find.text('pixel'), findsNothing);
    expect(find.textContaining('2 devices are paired'), findsOneWidget);
  });

  testWidgets('offline: says so, with since when, in the danger colour', (tester) async {
    await _show(
        tester,
        _Api(_info(
            state: 'Stopped',
            online: false,
            offlineSince: DateTime.now().subtract(const Duration(hours: 3)),
            devices: _devices)));
    expect(find.text('Remote access is offline'), findsOneWidget);
    expect(find.text('Offline'), findsWidgets);
    expect(find.textContaining('Offline since 3 h ago'), findsOneWidget);
  });

  testWidgets('a key about to expire and a Tailscale warning are flagged', (tester) async {
    await _show(
        tester,
        _Api(_info(
            keyExpiry: DateTime.now().add(const Duration(days: 9, hours: 1)),
            health: const ['Tailscale cannot reach the log server'])));
    expect(find.textContaining('in 9 days'), findsOneWidget);
    expect(find.text('Tailscale cannot reach the log server'), findsOneWidget);
  });

  testWidgets('no Tailscale container: explains and shows how to turn it on', (tester) async {
    await _show(
        tester,
        _Api(const NetworkInfo(installed: true, state: 'not running')));
    expect(find.text('Remote access is off'), findsOneWidget);
    expect(find.text('Turn on remote access'), findsOneWidget);
    expect(find.text(enableCommand), findsOneWidget);
    expect(find.text('This server'), findsNothing);
  });

  testWidgets('a silent Tailscale container is "unknown", not green', (tester) async {
    await _show(tester, _Api(const NetworkInfo(installed: true, state: 'unknown')));
    expect(find.text('Remote access did not answer'), findsOneWidget);
    expect(find.text('Unknown'), findsOneWidget);
    expect(find.text('This server'), findsNothing);
    expect(find.textContaining('Connected to Tailscale'), findsNothing);
    expect(find.textContaining('Paired devices'), findsNothing);
    expect(find.text('Turn on remote access'), findsNothing);
  });

  testWidgets('an old server asks to be updated', (tester) async {
    await _show(tester, _Api(const NetworkInfo(supported: false)));
    expect(find.text('Update the server'), findsOneWidget);
  });

  testWidgets('old scripts ask for the installer', (tester) async {
    await _show(tester, _Api(const NetworkInfo(outdated: true)));
    expect(find.text('Server scripts are not installed'), findsOneWidget);
    expect(find.textContaining('older than this page'), findsOneWidget);
    expect(find.byType(CommandBox), findsOneWidget);
  });

  test('parses what the server sends, ignoring unknown fields', () {
    final n = NetworkInfo.fromJson({
      'installed': true,
      'state': 'Running',
      'server': {'ips': ['100.64.0.1', 5], 'online': true, 'key_expiry': '2027-06-01T00:00:00Z', 'new': 1},
      'device_count': 1,
      'devices_online': 1,
      'devices': [
        {'name': 'pixel', 'ips': ['100.64.0.7'], 'online': true, 'connection': 'relay'}
      ],
    });
    expect(n.server!.ips, ['100.64.0.1']);
    expect(n.server!.keyExpiry, isNotNull);
    expect(n.devices!.single.connection, 'relay');
    expect(NetworkInfo.fromJson({'devices': null}).devices, isNull);
  });
}
