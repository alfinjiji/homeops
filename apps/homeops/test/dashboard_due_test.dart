import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/dashboard_screen.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/local_notifications.dart';
import 'package:homeops/src/models.dart';
import 'package:material_ui/material_ui.dart';

DateTime _day(int offset) {
  final n = DateTime.now();
  return DateTime.utc(n.year, n.month, n.day).add(Duration(days: offset));
}

Occurrence _occ(String bill, int offset, {int cents = 10000, int? paid}) =>
    Occurrence(
      id: '$bill$offset',
      billId: bill,
      dueDate: _day(offset),
      expectedCents: cents,
      paidCents: paid,
      status: paid == null ? 'upcoming' : 'partial',
      displayStatus: offset < 0 ? 'overdue' : 'upcoming',
      billName: bill,
      currency: 'INR',
    );

class _Api extends ApiClient {
  final Dashboard dashboard;
  _Api(this.dashboard)
    : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore());

  @override
  Future<Dashboard> getDashboard() async => dashboard;
  @override
  Future<List<Reminder>> getReminders() async => const [];
  @override
  Future<List<Note>> getNotes({String search = ''}) async => const [];
}

Future<void> _show(WidgetTester tester, Dashboard d) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(() {
    tester.view.resetPhysicalSize();
    tester.view.resetDevicePixelRatio();
  });
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: DashboardScreen(
          api: _Api(d),
          notifications: LocalNotifications(),
          onGo: (_) {},
          onOpenBill: (_) {},
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  group('BillDue.group (server without bills_due)', () {
    test('five future months of one bill become one row', () {
      final rows = BillDue.group([
        for (final d in [10, 40, 70, 100, 130]) _occ('Waste', d),
        _occ('Water', 20),
      ]);
      expect(rows.map((r) => r.name), ['Waste', 'Water']);
      expect(rows.first.nextDue, _day(10));
      expect(rows.first.totalCents, 10000);
      expect(rows.any((r) => r.hasOverdue), isFalse);
    });

    test('overdue months are added to the next due amount', () {
      final rows = BillDue.group([
        _occ('Waste', -40),
        _occ('Waste', -10, paid: 3000),
        _occ('Waste', 20),
        _occ('Waste', 50),
      ]);
      final r = rows.single;
      expect(r.nextDue, _day(20));
      expect(r.overdueCount, 2);
      expect(r.overdueSince, _day(-40));
      expect(r.overdueCents, 17000);
      expect(r.totalCents, 27000);
    });

    test('overdue with nothing ahead stays, and comes first', () {
      final rows = BillDue.group([_occ('Waste', 5), _occ('Gas', -3)]);
      expect(rows.map((r) => r.name), ['Gas', 'Waste']);
      expect(rows.first.nextDue, isNull);
      expect(rows.first.totalCents, 10000);
    });
  });

  test('bills_due from the server wins over the occurrence list', () {
    final d = Dashboard.fromJson({
      'counts': {},
      'upcoming_bills': [],
      'recent_payments': [],
      'bills_due': [
        {
          'bill_id': 'b1',
          'bill_name': 'Waste',
          'currency': 'INR',
          'next_due': '2027-01-15',
          'next_cents': 10000,
          'overdue_count': 1,
          'overdue_since': '2026-12-15',
          'overdue_cents': 10000,
        },
      ],
    });
    expect(d.billsDue.single.totalCents, 20000);
  });

  testWidgets('Due soon lists each bill once with overdue folded in', (
    tester,
  ) async {
    await _show(
      tester,
      Dashboard(
        counts: const {'overdue_bills': 1},
        upcomingBills: const [],
        recentPayments: const [],
        billsDue: [
          BillDue(
            billId: 'w',
            name: 'Waste management',
            nextDue: _day(10),
            nextCents: 10000,
            overdueCount: 1,
            overdueSince: _day(-20),
            overdueCents: 10000,
          ),
          BillDue(
            billId: 'e',
            name: 'Electricity',
            nextDue: _day(12),
            nextCents: 50000,
          ),
        ],
      ),
    );
    expect(find.text('Waste management'), findsOneWidget);
    expect(find.text('₹200.00'), findsOneWidget);
    expect(find.textContaining('Includes ₹100.00 overdue'), findsOneWidget);
    expect(find.text('₹500.00'), findsOneWidget);
    // Overdue is in Due soon, so it must not also claim "All clear".
    expect(find.text('All clear'), findsNothing);
    expect(find.text('Needs attention'), findsNothing);
  });

  testWidgets('a next due that was partly paid in advance says so', (tester) async {
    await _show(
      tester,
      Dashboard(
        counts: const {},
        upcomingBills: const [],
        recentPayments: const [],
        billsDue: [
          BillDue(
            billId: 'w',
            name: 'Waste management',
            nextDue: _day(10),
            nextCents: 5000,
            nextCarriedCents: 5000,
          ),
        ],
      ),
    );
    expect(find.text('₹50.00'), findsOneWidget);
    expect(find.textContaining('₹50.00 of this was already paid in advance'), findsOneWidget);
  });

  testWidgets('with nothing overdue the dashboard still says all clear', (
    tester,
  ) async {
    await _show(
      tester,
      Dashboard(
        counts: const {},
        upcomingBills: [_occ('Waste', 10), _occ('Waste', 40), _occ('Waste', 70)],
        recentPayments: const [],
      ),
    );
    expect(find.text('All clear'), findsOneWidget);
    expect(find.text('Waste'), findsOneWidget);
  });
}
