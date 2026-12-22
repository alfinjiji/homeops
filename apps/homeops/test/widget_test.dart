import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/app.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/local_notifications.dart';
import 'package:homeops/src/models.dart';
import 'package:homeops/features/bills_screen.dart';
import 'package:homeops/src/update_check.dart';

class FakeApiClient extends ApiClient {
  final bool empty;
  final bool broken;
  Map<String, Object?>? createdBill;
  int archiveCalls = 0;
  FakeApiClient({this.empty = false, this.broken = false})
      : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore());

  @override
  Future<ProfileData> getProfile() async => ProfileData(
        id: 'u1',
        email: 'test@home.test',
        displayName: 'Test Admin',
        isActive: true,
        memberships: const [
          ProfileMembership(
            householdId: 'hh1',
            householdName: 'Home',
            role: 'admin',
            timezone: 'UTC',
            currency: 'INR',
          ),
        ],
      );

  @override
  Future<Bill> createBill(Map<String, Object?> body) async {
    createdBill = body;
    return Bill(
      id: 'new-bill',
      name: body['name'].toString(),
      intervalMonths: (body['interval_months'] as int?) ?? 1,
      anchorDay: (body['anchor_day'] as int?) ?? 14,
      currency: 'INR',
    );
  }

  @override
  Future<void> archiveGrocery(String id) async {
    archiveCalls++;
  }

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
    await tester.tap(find.text('Server'));
    await tester.pumpAndSettle();
    // The tabs scroll on a phone: bring this one into view first.
    await tester.ensureVisible(find.text('Services'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Services'));
    await tester.pumpAndSettle();
    expect(find.text('web'), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
  });

  testWidgets('grocery detail shows batches earliest-first', (tester) async {
    _phoneSurface(tester);
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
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

  testWidgets('desktop sidebar avatar opens the profile page', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    await tester.pumpWidget(_shell(FakeApiClient()));
    await tester.pumpAndSettle();
    expect(find.text('Test Admin'), findsWidgets);
    await tester.tap(find.text('Test Admin').first);
    await tester.pumpAndSettle();
    // Section titles and their buttons share the same labels.
    expect(find.text('Change password'), findsWidgets);
    expect(find.text('Change email'), findsWidgets);
    expect(find.text('Log out'), findsOneWidget);
  });

  testWidgets('grocery detail can remove (archive) an item', (tester) async {
    _phoneSurface(tester);
    final fake = FakeApiClient();
    await tester.pumpWidget(_shell(fake));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Grocery').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Milk'));
    await tester.pumpAndSettle();
    expect(find.text('Remove'), findsOneWidget);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Remove Milk?'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
    await tester.pumpAndSettle();
    expect(fake.archiveCalls, 1);
  });

  testWidgets('add-bill dialog has no currency field and submits in place',
      (tester) async {
    // Wide surface: the Ahem test font makes dropdown labels far wider
    // than real glyphs at phone width.
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final fake = FakeApiClient();
    await tester.pumpWidget(MaterialApp(
      home: BillsScreen(api: fake, onOpenBill: (_) {}),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add bill').last);
    await tester.pumpAndSettle();
    expect(find.text('Currency'), findsNothing);
    await tester.enterText(
        find.widgetWithText(TextField, 'Name (e.g. Electricity)'),
        'Electricity');
    // The page header has its own "Add bill" button; target the dialog's.
    final submit = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, 'Add bill'));
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(fake.createdBill, isNotNull);
    expect(fake.createdBill!.containsKey('currency'), isFalse);
    expect(fake.createdBill!['name'], 'Electricity');
  });
}
