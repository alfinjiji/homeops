import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/utilities_screen.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/charts.dart';
import 'package:homeops/src/format.dart';
import 'package:homeops/src/live.dart';
import 'package:homeops/src/models.dart';
import 'package:homeops/src/widgets.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore()) {
    userRole = 'admin';
  }

  final payments = <Map<String, Object?>>[];

  @override
  Future<Dashboard> getDashboard() async => Dashboard(
    counts: const {},
    upcomingBills: const [],
    recentPayments: const [],
    billsOverview: [
      BillOverview(
        billId: 'b1',
        name: 'Electricity',
        category: 'Electricity',
        unit: 'kWh',
        lastPaidAt: DateTime(2026, 11, 8),
        lastPaidCents: 164700,
        lastUnits: 234,
      ),
    ],
  );

  @override
  Future<List<TrendPoint>> getBillTrends({
    String? billId,
    int months = 12,
  }) async => const [];

  @override
  Future<Occurrence> recordPayment(
    String billId,
    Map<String, Object?> body,
  ) async {
    payments.add({'bill': billId, ...body});
    return Occurrence(
      id: 'o1',
      billId: billId,
      dueDate: DateTime(2026, 12, 8),
      status: 'paid',
      displayStatus: 'paid',
    );
  }
}

void main() {
  test('small amounts are shown in a smaller unit, not as zero', () {
    expect(formatAmount(0.34, 'GB'), '340 MB');
    expect(formatAmount(0.000012, 'GB'), '12 KB');
    expect(formatAmount(1500, 'GB'), '1.5 TB');
    expect(formatAmount(0.45, 'kWh'), '450 Wh');
    expect(formatAmount(12, 'kWh'), '12 kWh');
    expect(formatAmount(0, 'GB'), '0 GB');
  });

  test('chart scales end on round numbers', () {
    expect(niceCeiling(1167.27), 1200);
    expect(niceCeiling(2210), 3000);
    expect(niceCeiling(0.0042), closeTo(0.005, 1e-9));
  });

  testWidgets('live data is replaced in place and survives a failed refresh', (
    tester,
  ) async {
    var n = 0;
    var fail = false;
    await tester.pumpWidget(
      MaterialApp(
        home: LiveBuilder<int>(
          load: () async {
            if (fail) throw ApiNetworkException('down');
            return ++n;
          },
          interval: const Duration(seconds: 5),
          builder: (context, value, live) => ListView(
            children: [
              Text('value $value${live.error == null ? '' : ' (old)'}'),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('value 1'), findsOneWidget);

    await tester.pump(const Duration(seconds: 5));
    expect(find.byType(LoadingList), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('value 2'), findsOneWidget);

    fail = true;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('value 2 (old)'), findsOneWidget);
  });

  testWidgets(
    'utilities shows the last payment and records a new one with units',
    (tester) async {
      tester.view.physicalSize = const Size(800, 1400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final api = _Api();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: UtilitiesScreen(api: api, onOpenBill: (_) {}),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Last paid 8 Nov 2026 · 234 kWh'),
        findsOneWidget,
      );
      // The other common bills can be added in one tap.
      expect(find.byKey(const ValueKey('add-Water')), findsOneWidget);
      expect(find.byKey(const ValueKey('add-Electricity')), findsNothing);

      await tester.tap(find.text('Enter or upload bill'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Amount paid (INR)'),
        '1840.50',
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'Units used (kWh, from the bill)'),
        '251',
      );
      await tester.ensureVisible(find.text('Save payment'));
      await tester.tap(find.text('Save payment'));
      await tester.pumpAndSettle();
      expect(api.payments.single['bill'], 'b1');
      expect(api.payments.single['paid_amount_cents'], 184050);
      expect(api.payments.single['units'], 251);
    },
  );
}
