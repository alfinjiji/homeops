// Drives every create/edit/action control through the UI and checks the API
// call it makes.
import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/app.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/local_notifications.dart';
import 'package:homeops/src/models.dart';
import 'package:material_ui/material_ui.dart';

import 'widget_test.dart' as base;

class RecordingApi extends base.FakeApiClient {
  final calls = <String>[];
  RecordingApi() {
    userRole = 'admin';
    userEmail = 'test@home.test';
  }

  Bill get _bill => Bill(
    id: 'bill1',
    name: 'Electricity',
    intervalMonths: 1,
    anchorDay: 14,
    expectedCents: 124000,
    currency: 'INR',
    nextOccurrence: Occurrence(
      id: 'occ1',
      billId: 'bill1',
      dueDate: DateTime.now().add(const Duration(days: 2)),
      expectedCents: 124000,
      paidCents: 24000,
      status: 'partial',
      displayStatus: 'partial',
    ),
  );

  @override
  Future<Bill> getBill(String id) async => _bill;
  @override
  Future<List<TrendPoint>> getBillTrends({
    String? billId,
    int months = 12,
  }) async => const [];
  @override
  Future<List<ReceiptFile>> getReceipts(String billId, String occId) async =>
      const [];
  @override
  Future<Occurrence> payOccurrence(
    String billId,
    String occId,
    Map<String, Object?> body,
  ) async {
    calls.add('pay ${body['paid_amount_cents']}');
    return _bill.nextOccurrence!;
  }

  @override
  Future<GroceryItem> createGrocery(Map<String, Object?> body) async {
    calls.add('grocery ${body['name']} ${body['quantity']}');
    return (await getGrocery()).first;
  }

  @override
  Future<AdjustResult> adjustStock(
    String itemId,
    double delta,
    String kind, {
    String? note,
    String? clientOpId,
    String? batchId,
    DateTime? expiryDate,
  }) async {
    calls.add('adjust $kind $delta $note');
    return const AdjustResult.applied({}, 'op');
  }

  @override
  Future<List<ShoppingList>> getShoppingLists() async => const [
    ShoppingList(
      id: 'l1',
      name: 'Weekly',
      status: 'open',
      items: [
        ShoppingItem(
          id: 's1',
          listId: 'l1',
          groceryItemId: 'item1',
          name: 'Milk',
          quantityNeeded: 2,
          unit: 'L',
          checked: false,
        ),
        ShoppingItem(id: 's2', listId: 'l1', name: 'Soap', checked: false),
      ],
    ),
  ];
  @override
  Future<void> addShoppingItem(String id, Map<String, Object?> body) async =>
      calls.add('item ${body['name']}');
  @override
  Future<void> patchShoppingItem(
    String l,
    String i,
    Map<String, Object?> body,
  ) async => calls.add('check $i ${body['checked']}');
  @override
  Future<void> restockShoppingItem(String l, String i, double q) async =>
      calls.add('restock $i $q');
  @override
  Future<void> completeShoppingList(String id) async => calls.add('done $id');
  @override
  Future<ShoppingList> createListFromLowStock() async {
    calls.add('lowstock');
    return (await getShoppingLists()).first;
  }

  @override
  Future<List<Reminder>> getReminders() async => [
    Reminder(
      id: 'r1',
      kind: 'standalone',
      title: 'Filter',
      status: 'pending',
      scheduledFor: DateTime.now(),
    ),
  ];
  @override
  Future<Reminder> createReminder(Map<String, Object?> body) async {
    calls.add('reminder ${body['title']}');
    return (await getReminders()).first;
  }

  @override
  Future<void> completeReminder(String id) async => calls.add('complete $id');
  @override
  Future<void> snoozeReminder(String id, {int days = 1}) async =>
      calls.add('snooze $days');

  @override
  Future<List<Note>> getNotes({String search = ''}) async => const [
    Note(
      id: 'n1',
      title: 'Wifi',
      body: 'secret',
      pinned: false,
      tags: [],
      authorId: 'u1',
    ),
  ];
  @override
  Future<Note> createNote(Map<String, Object?> body) async {
    calls.add('note ${body['title']}');
    return (await getNotes()).first;
  }

  @override
  Future<Note> patchNote(String id, Map<String, Object?> body) async {
    calls.add('edit ${body['title']}');
    return (await getNotes()).first;
  }

  @override
  Future<void> archiveNote(String id) async => calls.add('archive $id');

  @override
  Future<Household> getHousehold() async => const Household(
    id: 'hh1',
    name: 'Home',
    timezone: 'UTC',
    defaultCurrency: 'INR',
  );
  @override
  Future<List<Member>> getMembers() async => const [
    Member(
      id: 'u2',
      email: 'sam@home.test',
      displayName: 'Sam',
      role: 'member',
      isActive: true,
      telegramLinked: false,
    ),
  ];
  @override
  Future<Map<String, dynamic>> createInvite(String email, String role) async {
    calls.add('invite $email $role');
    return {'code': 'CODE123'};
  }

  @override
  Future<Member> patchMember(String id, Map<String, Object?> body) async {
    calls.add('member $body');
    return (await getMembers()).first;
  }

  @override
  Future<Map<String, dynamic>> telegramLinkCode() async => {'code': '123456'};

  @override
  Future<ProfileData> updateDisplayName(String name) async {
    calls.add('rename $name');
    return getProfile();
  }

  @override
  Future<Map<String, dynamic>> serverAction(String s, String action) async {
    calls.add('server $s $action');
    return {};
  }
}

Future<RecordingApi> _open(WidgetTester tester, String page) async {
  tester.view.physicalSize = const Size(1280, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final api = RecordingApi();
  await tester.pumpWidget(
    MaterialApp(
      home: AppShell(
        api: api,
        notifications: LocalNotifications(),
        onLogout: () {},
        onBaseUrlChanged: (_) {},
        updateCheck: (_) async => null,
        appVersionOverride: '0.0.0',
      ),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.text(page).first);
  await tester.pumpAndSettle();
  return api;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

Finder _field(String label) => find.widgetWithText(TextField, label);

Finder _inDialog(String text) => find.descendant(
  of: find.byWidgetPredicate((w) => w is AlertDialog || w is Dialog),
  matching: find.text(text),
);

void main() {
  testWidgets('part-paid bill pre-fills only the remainder', (tester) async {
    final api = await _open(tester, 'Bills');
    await _tap(tester, find.text('Electricity'));
    expect(find.textContaining('Part paid'), findsOneWidget);
    await _tap(tester, find.text('Mark as paid'));
    await _tap(tester, find.text('Confirm payment'));
    expect(api.calls, ['pay 100000']);
  });

  testWidgets('grocery: add item and record a correction', (tester) async {
    final api = await _open(tester, 'Grocery');
    await _tap(tester, find.text('Add item'));
    await tester.enterText(_field('Name'), 'Eggs');
    await _tap(tester, _inDialog('Add item'));
    await _tap(tester, find.byTooltip('Adjust Milk'));
    await _tap(tester, find.text('Correction'));
    await _tap(tester, find.text('Take away'));
    await _tap(tester, find.text('Save change'));
    expect(find.text('Adjust needs a reason'), findsOneWidget);
    await tester.enterText(_field('Reason (required)'), 'spilt');
    await _tap(tester, find.text('Save change'));
    expect(api.calls, ['grocery Eggs 1.0', 'adjust adjust -1.0 spilt']);
  });

  testWidgets('shopping: add, check, restock, low stock, done', (tester) async {
    final api = await _open(tester, 'Shopping');
    await _tap(tester, find.text('Add item'));
    await tester.enterText(_field('Item'), 'Tea');
    await _tap(tester, _inDialog('Add'));
    await _tap(tester, find.text('Soap'));
    await _tap(tester, find.text('Milk'));
    await _tap(tester, find.text('Restock + check'));
    await _tap(tester, find.text('Add low-stock items'));
    await _tap(tester, find.text('Mark list done'));
    expect(api.calls, [
      'item Tea',
      'check s2 true',
      'restock s1 2.0',
      'lowstock',
      'done l1',
    ]);
  });

  testWidgets('reminders: create, complete, snooze', (tester) async {
    final api = await _open(tester, 'Reminders');
    await _tap(tester, find.text('New reminder'));
    await tester.enterText(_field('Title'), 'Call plumber');
    await _tap(tester, find.text('Create'));
    await _tap(tester, find.text('Complete'));
    await _tap(tester, find.text('Snooze'));
    await _tap(tester, find.text('1 week'));
    expect(api.calls, ['reminder Call plumber', 'complete r1', 'snooze 7']);
    expect(find.textContaining('Snoozed. It returns on'), findsOneWidget);
  });

  testWidgets('notes: create, edit, archive with confirmation', (tester) async {
    final api = await _open(tester, 'Notes');
    await _tap(tester, find.text('New note'));
    await tester.enterText(_field('Title'), 'Gas');
    await _tap(tester, find.text('Save'));
    await _tap(tester, find.text('Wifi'));
    await _tap(tester, find.text('Save'));
    await _tap(tester, find.text('Wifi'));
    await _tap(tester, find.text('Archive'));
    await _tap(tester, find.widgetWithText(FilledButton, 'Archive'));
    expect(api.calls, ['note Gas', 'edit Wifi', 'archive n1']);
  });

  testWidgets('settings: invite, member role, telegram code', (tester) async {
    final api = await _open(tester, 'Settings');
    await _tap(tester, find.text('Invite member'));
    await _tap(tester, find.text('Create invite'));
    expect(find.text('Enter a valid email address'), findsOneWidget);
    await tester.enterText(_field('Email'), 'new@home.test');
    await _tap(tester, find.text('Create invite'));
    expect(find.text('CODE123'), findsOneWidget);
    await _tap(tester, find.text('Copy & close'));
    await _tap(tester, find.byTooltip('Manage Sam'));
    await _tap(tester, find.text('Make admin'));
    await _tap(tester, find.text('Link'));
    expect(find.text('/link 123456'), findsOneWidget);
    expect(api.calls, ['invite new@home.test member', 'member {role: admin}']);
  });

  testWidgets('server: stop stays disabled until the name matches', (
    tester,
  ) async {
    final api = await _open(tester, 'Server');
    await _tap(tester, find.text('Services'));
    await _tap(tester, find.text('Stop'));
    final stop = find.widgetWithText(FilledButton, 'Stop');
    expect(tester.widget<FilledButton>(stop).onPressed, isNull);
    await tester.enterText(_field('Service name'), 'web');
    await tester.pumpAndSettle();
    await _tap(tester, stop);
    expect(api.calls, ['server s1 stop']);
  });

  testWidgets('profile: rename', (tester) async {
    final api = await _open(tester, 'Test Admin');
    await tester.enterText(_field('Name'), 'Renamed');
    await _tap(tester, find.text('Save name'));
    expect(api.calls, ['rename Renamed']);
  });

  testWidgets('phone: bill detail has a back button', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: AppShell(
          api: RecordingApi(),
          notifications: LocalNotifications(),
          onLogout: () {},
          onBaseUrlChanged: (_) {},
          updateCheck: (_) async => null,
          appVersionOverride: '0.0.0',
        ),
      ),
    );
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Bills'));
    await _tap(tester, find.text('Electricity'));
    await _tap(tester, find.byTooltip('Back'));
    expect(find.text('Search bills or providers'), findsOneWidget);
  });
}
