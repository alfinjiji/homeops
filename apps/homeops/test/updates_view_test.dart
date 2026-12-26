import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/updates_view.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models_system.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';

Map<String, Object?> _check({int behind = 2, Object? error, List<String> local = const []}) => {
      'checked_at': DateTime.now().toUtc().toIso8601String(),
      'branch': 'main',
      'error': error,
      'current': {'sha': 'aaaaaaaaaa', 'version': '0.7.2+30'},
      'latest': {'sha': 'bbbbbbbbbb', 'version': '0.8.0+31'},
      'behind': behind,
      'ahead': 0,
      'commits': [
        for (var i = 0; i < behind; i++)
          {'sha': 'c$i', 'subject': 'Change number $i', 'date': '2026-12-20T10:00:00+00:00'},
      ],
      'local_changes': local,
    };

Map<String, Object?> _run(String state, {List<String>? done, String? error, bool rolledBack = false}) => {
      'id': 'run-1',
      'action': 'apply',
      'state': state,
      'started_at': DateTime.now().toUtc().toIso8601String(),
      'finished_at': state == 'running' ? null : DateTime.now().toUtc().toIso8601String(),
      'error': error,
      'rolled_back': rolledBack,
      'from': 'aaaaaaaaaa',
      'to': 'bbbbbbbbbb',
      'steps': [
        for (final (k, l) in [('fetch', 'Download the new version'), ('build', 'Build the new images (the slow part)')])
          {
            'key': k,
            'label': l,
            'state': (done ?? []).contains(k) ? 'done' : (state == 'running' ? 'running' : 'pending'),
          },
      ],
    };

class FakeUpdateApi extends ApiClient {
  FakeUpdateApi() : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore()) {
    userRole = 'admin';
  }

  UpdateInfo info = UpdateInfo.fromJson({'installed': true, 'branch': 'main', 'check': _check()});
  final requested = <String>[];
  Object? error;

  @override
  Future<UpdateInfo> getServerUpdate() async => info;

  @override
  Future<String> requestServerUpdate(String action) async {
    requested.add(action);
    if (error != null) throw error!;
    return 'run-1';
  }
}

Future<void> _show(WidgetTester tester, ApiClient api,
    {double width = 390, Brightness brightness = Brightness.light}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(brightness),
    home: Scaffold(body: UpdatesView(api: api)),
  ));
  await tester.pump(const Duration(milliseconds: 300));
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('shows the new version and what is in it', (tester) async {
    await _show(tester, FakeUpdateApi());
    expect(find.text('v0.7.2'), findsOneWidget);
    expect(find.text('Update available'), findsOneWidget);
    expect(find.text('v0.8.0'), findsOneWidget);
    expect(find.text('Change number 0'), findsOneWidget);
    expect(find.text('Update now'), findsOneWidget);
  });

  testWidgets('up to date: no update button, no change list', (tester) async {
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({'installed': true, 'check': _check(behind: 0)});
    await _show(tester, api);
    expect(find.text('Up to date'), findsOneWidget);
    expect(find.text('Update now'), findsNothing);
    expect(find.textContaining('What’s new'), findsNothing);
  });

  testWidgets('Update now asks first, then sends apply with confirmation', (tester) async {
    final api = FakeUpdateApi();
    await _show(tester, api);
    await tester.tap(find.text('Update now'));
    await tester.pumpAndSettle();
    expect(find.text('Update to v0.8.0?'), findsOneWidget);
    expect(find.textContaining('goes back to the old one by itself'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(api.requested, isEmpty);
    await tester.tap(find.text('Update now'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Update now').last);
    await tester.pump();
    await tester.pump();
    expect(api.requested, ['apply']);
  });

  testWidgets('a run in progress shows its steps and blocks a second one', (tester) async {
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({
        'installed': true,
        'check': _check(),
        'status': _run('running', done: ['fetch']),
      });
    await _show(tester, api);
    expect(find.text('Updating…'), findsOneWidget);
    expect(find.text('Download the new version'), findsOneWidget);
    expect(find.text('Build the new images (the slow part)'), findsOneWidget);
    expect(find.text('Working…'), findsOneWidget);
    final check = tester.widget<OutlinedButton>(find.widgetWithText(OutlinedButton, 'Check now'));
    expect(check.onPressed, isNull);
    await tester.pumpWidget(const SizedBox()); // stops the poll timer
  });

  testWidgets('an update that found nothing to do shows a short note, not a stuck stepper', (tester) async {
    final done = _run('succeeded', done: ['fetch']);
    // What an older helper wrote: later steps left pending.
    for (final st in done['steps'] as List) {
      if ((st as Map)['key'] != 'fetch') st['state'] = 'pending';
    }
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({'installed': true, 'check': _check(behind: 0), 'status': done});
    await _show(tester, api);
    expect(find.textContaining('already on the latest version'), findsOneWidget);
    expect(find.text('Progress'), findsNothing);
    expect(find.text('Build the new images (the slow part)'), findsNothing);
    expect(find.text('Go back to the previous version'), findsNothing,
        reason: 'rollback lives in History, not on the page');
  });

  testWidgets('steps that never ran read as not run', (tester) async {
    final run = _run('failed', done: ['fetch'], error: 'The server has uncommitted changes');
    for (final st in run['steps'] as List) {
      if ((st as Map)['key'] != 'fetch') st['state'] = 'skipped';
    }
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({'installed': true, 'check': _check(), 'status': run});
    await _show(tester, api);
    expect(find.text('Not run'), findsWidgets);
  });

  testWidgets('a failed update that went back says so', (tester) async {
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({
        'installed': true,
        'check': _check(),
        'status': _run('failed', error: 'Building the images failed: boom', rolledBack: true),
      });
    await _show(tester, api);
    expect(find.text('Update failed — went back'), findsOneWidget);
    expect(find.text('Building the images failed: boom'), findsOneWidget);
  });

  testWidgets('local changes on the server block the button and say why', (tester) async {
    final api = FakeUpdateApi()
      ..info = UpdateInfo.fromJson({
        'installed': true,
        'check': _check(local: ['infra/.env.example']),
      });
    await _show(tester, api);
    expect(find.textContaining('local changes'), findsOneWidget);
    final b = tester.widget<FilledButton>(find.byType(FilledButton).first);
    expect(b.onPressed, isNull);
  });

  testWidgets('not installed explains how to install', (tester) async {
    final api = FakeUpdateApi()..info = const UpdateInfo(installed: false);
    await _show(tester, api);
    expect(find.textContaining('update helper'), findsOneWidget);
    expect(find.textContaining('install.sh'), findsOneWidget);
  });

  testWidgets('an older server without the page explains itself', (tester) async {
    final api = FakeUpdateApi()..info = const UpdateInfo(supported: false);
    await _show(tester, api);
    expect(find.text('Update the server'), findsOneWidget);
  });

  testWidgets('a refused request is shown, not thrown', (tester) async {
    final api = FakeUpdateApi()..error = const ApiException(409, 'conflict', 'An update is already running');
    await _show(tester, api);
    await tester.tap(find.text('Check now'));
    await tester.pump();
    await tester.pump();
    expect(find.textContaining('already running'), findsOneWidget);
  });

  for (final width in [320.0, 1200.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('fits $width px, ${brightness.name}', (tester) async {
        final api = FakeUpdateApi()
          ..info = UpdateInfo.fromJson({
            'installed': true,
            'branch': 'main',
            'check': _check(behind: 5),
            'status': _run('failed', error: 'Building the images failed: ' * 6),
          });
        await _show(tester, api, width: width, brightness: brightness);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
