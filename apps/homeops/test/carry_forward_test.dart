import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/bill_forms.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';

class _Api extends ApiClient {
  _Api() : super(baseUrl: 'http://t', tokenStore: MemoryTokenStore());
  final bodies = <Map<String, Object?>>[];

  @override
  Future<Occurrence> payOccurrence(String billId, String occId, Map<String, Object?> body) async {
    bodies.add(body);
    return Occurrence(
      id: occId,
      billId: billId,
      dueDate: DateTime(2026, 12, 15),
      status: 'paid',
      displayStatus: 'paid',
    );
  }
}

Future<_Api> _open(WidgetTester tester, {int? paid}) async {
  tester.view.physicalSize = const Size(390, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = _Api();
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(Brightness.light),
    home: Scaffold(
      body: PaymentSheet(
        api: api,
        billId: 'b1',
        billName: 'Waste',
        currency: 'INR',
        occurrence: Occurrence(
          id: 'o1',
          billId: 'b1',
          dueDate: DateTime(2026, 12, 15),
          expectedCents: 10000,
          paidCents: paid,
          status: paid == null ? 'upcoming' : 'partial',
          displayStatus: 'upcoming',
        ),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return api;
}

void main() {
  testWidgets('paying exactly what is due shows no warning', (tester) async {
    await _open(tester);
    expect(find.text('Apply the extra to the next due'), findsNothing);
  });

  testWidgets('paying more warns and sends carry_forward', (tester) async {
    final api = await _open(tester);
    await tester.enterText(find.byType(TextField).first, '250');
    await tester.pump();
    expect(find.textContaining('₹150.00 is more than this due'), findsOneWidget);
    expect(find.text('Apply the extra to the next due'), findsOneWidget);
    await tester.tap(find.text('Confirm payment'));
    await tester.pumpAndSettle();
    expect(api.bodies.single['paid_amount_cents'], 25000);
    expect(api.bodies.single['carry_forward'], true);
  });

  testWidgets('the extra can be kept on this payment', (tester) async {
    final api = await _open(tester);
    await tester.enterText(find.byType(TextField).first, '250');
    await tester.pump();
    await tester.tap(find.byType(Checkbox));
    await tester.pump();
    expect(find.textContaining('next due is unchanged'), findsOneWidget);
    await tester.tap(find.text('Confirm payment'));
    await tester.pumpAndSettle();
    expect(api.bodies.single.containsKey('carry_forward'), false);
  });

  testWidgets('after a part payment only the rest counts as due', (tester) async {
    await _open(tester, paid: 4000);
    // 60.00 is left, so 70.00 is 10.00 too much.
    await tester.enterText(find.byType(TextField).first, '70');
    await tester.pump();
    expect(find.textContaining('₹10.00 is more than this due'), findsOneWidget);
  });
}
