import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/app.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/local_notifications.dart';
import 'package:homeops/src/models.dart';
import 'package:homeops/src/update_check.dart';

class FakeApiClient extends ApiClient {
  final bool empty;
  final bool broken;
  FakeApiClient({this.empty = false, this.broken = false})
      : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore());

  @override
  Future<Dashboard> getDashboard() async {
    if (broken) throw const ApiNetworkException('offline');
    if (empty) {
      return const Dashboard(
          counts: {}, upcomingBills: [], recentPayments: []);
    }
    return Dashboard(counts: const {
      'overdue_bills': 1,
      'due_this_week': 1,
      'expiring_soon': 1,
      'expired_items': 0,
      'low_stock_items': 2,
      'open_reminders': 3,
    }, upcomingBills: [
      Occurrence(
        id: 'occ1',
        billId: 'bill1',
        dueDate: DateTime.now().subtract(const Duration(days: 2)),
        expectedCents: 124000,
        status: 'upcoming',
        displayStatus: 'overdue',
        billName: 'Electricity',
        currency: 'INR',
      ),
    ], recentPayments: const []);
  }

  @override
  Future<List<Bill>> getBills() async => empty
      ? const []
      : [
          Bill(
            id: 'bill1',
            name: 'Electricity',
            provider: 'Power Utility',
            intervalMonths: 1,
            anchorDay: 14,
            expectedCents: 124000,
            currency: 'INR',
            lastPaid: LastPaid(
              paidAt: DateTime(2026, 11, 12),
              amountCents: 124000,
              currency: 'INR',
              paymentMethod: 'UPI',
            ),
            nextOccurrence: Occurrence(
              id: 'occ1',
              billId: 'bill1',
              dueDate: DateTime.now().subtract(const Duration(days: 2)),
              expectedCents: 124000,
              status: 'upcoming',
              displayStatus: 'overdue',
            ),
          ),
        ];

  @override
  Future<List<Reminder>> getReminders() async => const [];

  @override
  Future<List<Note>> getNotes({String search = ''}) async => const [];

  @override
  Future<List<GroceryItem>> getGrocery({String? location, String query = ''}) async =>
      [
        GroceryItem(
          id: 'item1',
          name: 'Milk',
          location: 'fridge',
          unit: 'L',
          quantity: 3,
          lowStockThreshold: 2,
          isLowStock: false,
          expiryDate: DateTime.now().add(const Duration(days: 1)),
          expiryStatus: 'expiring_soon',
          daysToExpiry: 1,
          batches: [
            GroceryBatch(
                id: 'b1',
                quantity: 1,
                expiryDate: DateTime.now().add(const Duration(days: 1))),
            GroceryBatch(
                id: 'b2',
                quantity: 2,
                expiryDate: DateTime.now().add(const Duration(days: 10))),
          ],
        ),
      ];

  @override
  Future<List<Map<String, dynamic>>> getMovements(String itemId) async => const [];

  @override
  Future<List<ServerHost>> getServerHosts() async => [
        ServerHost(
          id: 'h1',
          name: 'home-server',
          hostname: 'home-server',
          stale: false,
        ),
      ];

  @override
  Future<List<ServerService>> getServerServices() async => [
        ServerService(
          id: 's1',
          hostName: 'home-server',
          composeProject: 'infra',
          serviceName: 'web',
          containerName: 'infra-web-1',
          image: 'caddy:2',
          status: 'running',
          health: 'healthy',
          stale: false,
        ),
      ];
}

Widget _shell(
  FakeApiClient api, {
  Future<UpdateInfo?> Function(String currentVersion)? updateCheck,
  String version = '0.1.0',
}) {
  return MaterialApp(
    home: AppShell(
      api: api,
      notifications: LocalNotifications(),
      onLogout: () {},
      onBaseUrlChanged: (_) {},
      updateCheck: updateCheck ?? (_) async => null,
      appVersionOverride: version,
    ),
  );
}

void _phoneSurface(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
}

void main() {
  testWidgets('dashboard shows overdue electricity and counts', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    expect(find.textContaining('Electricity'), findsWidgets);
    expect(find.text('Overdue'), findsOneWidget);
    expect(find.text('Low stock'), findsWidgets);
  });

  testWidgets('tapping Bills shows last-paid information', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Bills').first);
    await tester.pumpAndSettle();
    expect(find.text('Electricity'), findsWidgets);
    expect(find.textContaining('last paid'), findsWidgets);
  });

  testWidgets('server screen lists services from the snapshot', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Server'));
    await tester.pumpAndSettle();
    expect(find.text('Home server'), findsOneWidget);
    expect(find.text('web'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
  });

  testWidgets('grocery detail shows batches earliest-first', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocery').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Milk'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Batches (earliest expiry first)'), findsOneWidget);
    expect(find.textContaining('1 L'), findsWidgets);
    expect(find.textContaining('expires'), findsWidgets);
  });

  testWidgets('empty dashboard shows the all-caught-up state', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient(empty: true)));
    await tester.pumpAndSettle();
    expect(find.text('Nothing needs attention'), findsOneWidget);
    // Bottom nav stays pinned to the screen bottom in the empty state.
    final nav = find.byType(NavigationBar);
    expect(nav, findsOneWidget);
    expect(tester.getBottomLeft(nav).dy, closeTo(844, 1));
  });

  testWidgets('error state keeps the bottom nav pinned at the bottom', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient(broken: true)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Check the VPN'), findsWidgets);
    final nav = find.byType(NavigationBar);
    expect(nav, findsOneWidget);
    expect(tester.getBottomLeft(nav).dy, closeTo(844, 1));
  });

  testWidgets('update banner appears when a newer release exists', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(
      FakeApiClient(),
      version: '0.1.0',
      updateCheck: (_) async => const UpdateInfo(
        latestVersion: '9.9.9',
        tag: 'v9.9.9',
        htmlUrl: 'https://example.com/releases/v9.9.9',
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining('v9.9.9 is available'), findsOneWidget);
    expect(find.text('View release'), findsOneWidget);
  });
}
