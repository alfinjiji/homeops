import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/storage_view.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models_media.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';

class FakeStorageApi extends ApiClient {
  FakeStorageApi() : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore());

  StorageStatus status = const StorageStatus(true, 'ok', 4000, 200, [
    StorageDisk('disk1', true, 1000, 100),
    StorageDisk('disk2', true, 3000, 100),
  ]);
  bool fail = false;
  final asked = <(String?, String?, String?)>[];

  @override
  Future<StorageStatus> getStorage() async {
    if (fail) throw const ApiNetworkException('down');
    return status;
  }

  @override
  Future<StorageUsage> getStorageUsage() async => const StorageUsage(
      [StorageTotal('photo', 1, 5)], [StorageTotal('Bo', 2, 9)]);

  @override
  Future<StorageFilePage> getStorageFiles({String? disk, String? type, String? cursor}) async {
    asked.add((disk, type, cursor));
    return cursor == null
        ? const StorageFilePage([StorageFile('1', 'photo', 'beach.jpg', 5, 'Bo', 'disk1')], 'next')
        : const StorageFilePage([StorageFile('2', 'receipt', 'water.pdf', 9, 'Bo', null)], null);
  }
}

Future<void> _show(WidgetTester tester, FakeStorageApi api) async {
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(Brightness.light),
    home: Scaffold(body: StorageView(api: api)),
  ));
  await tester.pumpAndSettle();
}

Future<void> _tap(WidgetTester tester, String text) async {
  await tester.ensureVisible(find.text(text));
  await tester.tap(find.text(text));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('drives, types and members', (tester) async {
    await _show(tester, FakeStorageApi());
    expect(find.text('Healthy'), findsOneWidget);
    expect(find.text('Online'), findsNWidgets(2));
    await _tap(tester, 'By type');
    expect(find.text('Photos'), findsOneWidget);
    await _tap(tester, 'By member');
    expect(find.text('Bo'), findsOneWidget);
    expect(find.text('2 files'), findsOneWidget);
  });

  testWidgets('a missing drive is named', (tester) async {
    final api = FakeStorageApi()
      ..status = const StorageStatus(true, 'degraded', 3000, 100, [
        StorageDisk('disk1', false, null, null),
        StorageDisk('disk2', true, 3000, 100),
      ]);
    await _show(tester, api);
    expect(find.text('disk1 is missing'), findsOneWidget);
    expect(find.text('Degraded'), findsOneWidget);
    expect(find.text('Not connected'), findsOneWidget);
  });

  testWidgets('offline, not set up and error states', (tester) async {
    final api = FakeStorageApi()..status = const StorageStatus(true, 'offline', 0, 0, []);
    await _show(tester, api);
    expect(find.text('Storage offline'), findsOneWidget);
    expect(find.text('Unavailable'), findsOneWidget);

    api.status = const StorageStatus(false, 'ok', 0, 0, []);
    await _tap(tester, 'Storage offline');
    await tester.tap(find.byTooltip('Refresh'));
    await tester.pumpAndSettle();
    expect(find.text('External storage is not set up'), findsOneWidget);
  });

  testWidgets('a load failure can be retried', (tester) async {
    final api = FakeStorageApi()..fail = true;
    await _show(tester, api);
    expect(find.textContaining('reach the server'), findsOneWidget);
  });

  testWidgets('files filter by drive and load more', (tester) async {
    final api = FakeStorageApi();
    await _show(tester, api);
    await _tap(tester, 'Files');
    expect(find.text('beach.jpg'), findsOneWidget);
    await _tap(tester, 'Load more');
    expect(find.text('water.pdf'), findsOneWidget);
    expect(find.text('Bo · drive not connected'), findsOneWidget);
    await _tap(tester, 'disk2');
    expect(api.asked.last, ('disk2', null, null));
  });
}
