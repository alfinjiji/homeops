import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/features/server_screen.dart';
import 'package:homeops/features/system_view.dart';
import 'package:homeops/features/tasks_view.dart';
import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/models_media.dart';
import 'package:homeops/src/models_system.dart';
import 'package:homeops/src/theme.dart';
import 'package:material_ui/material_ui.dart';

const _gb = 1024 * 1024 * 1024;

SystemInfo _info({bool outdated = false, DateTime? updatedAt, List<CleanupJob> jobs = const []}) =>
    SystemInfo(
      installed: true,
      outdated: outdated,
      updatedAt: updatedAt ?? DateTime.now(),
      specs: const ServerSpecs(
        model: 'Mini PC',
        cpu: 'Test CPU',
        cores: 2,
        memoryBytes: 2 * _gb,
        os: 'Test Linux',
        drives: [ServerDrive('sda', 'Disk', 120 * _gb, 'ssd')],
        addresses: ['192.0.2.10'],
        uptimeSeconds: 90000,
      ),
      drive: DriveUse(
        100 * _gb,
        40 * _gb,
        55 * _gb,
        const [SizedItem('swap', 16 * _gb), SizedItem('docker', 6 * _gb), SizedItem('new_kind', _gb)],
        DateTime.now(),
      ),
      advice: const [SizedItem('unallocated', 50 * _gb), SizedItem('swap', 16 * _gb)],
      cleanup: const [
        CleanupOption('docker_leftovers', 2 * _gb, [SizedItem('Build cache', 2 * _gb)]),
        CleanupOption('logs', _gb ~/ 2, []),
      ],
      jobs: jobs,
    );

TasksInfo _tasks({List<ProcessInfo>? processes, bool installed = true}) => TasksInfo(
      installed: installed,
      updatedAt: DateTime.now(),
      processes: processes,
      services: const [
        SystemService('ssh.service', 'Secure shell', 'active', 'running'),
        SystemService('web.service', 'Web server', 'failed', 'failed', ['port in use']),
      ],
      timers: [
        ScheduledTimer('a.timer', 'backup.service',
            result: 'success',
            lastRun: DateTime.now().subtract(const Duration(hours: 1)),
            nextRun: DateTime.now().add(const Duration(days: 1))),
        const ScheduledTimer('b.timer', 'trim.service'),
      ],
      cron: const [CronJob('@daily', 'root', 'logrotate')],
    );

class FakeSystemApi extends ApiClient {
  FakeSystemApi({String role = 'admin'})
      : super(baseUrl: 'http://test', tokenStore: MemoryTokenStore()) {
    userRole = role;
  }

  SystemInfo system = _info();
  TasksInfo tasks = _tasks(processes: const [
    ProcessInfo(1, 'database', 'postgres', 2, 900),
    ProcessInfo(2, 'builder', 'root', 30, 100),
  ]);

  final started = <List<String>>[];
  Object? startError;

  @override
  Future<void> startCleanup(List<String> actions) async {
    started.add(actions);
    if (startError != null) throw startError!;
  }

  @override
  Future<SystemInfo> getSystem() async => system;

  @override
  Future<TasksInfo> getTasks() async => tasks;

  @override
  Future<HostHealth> getHostHealth() async => HostHealth.fromJson({
        'host': {'name': 'home-server'},
        'latest': {
          'ts': DateTime.now().toUtc().toIso8601String(),
          'disks': [
            {'mount': '/', 'kind': 'system', 'used_bytes': 40, 'total_bytes': 100},
          ],
        },
      });
}

Future<void> _show(WidgetTester tester, Widget view,
    {double width = 390, Brightness brightness = Brightness.light, bool settle = true}) async {
  tester.view.physicalSize = Size(width, 2400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
    theme: buildHomeOpsTheme(brightness),
    home: Scaffold(body: view),
  ));
  // A spinner never settles.
  settle ? await tester.pumpAndSettle() : await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pumpAndSettle();
  await tester.tap(f);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('system: drive, cleanup sizes, advice and specs', (tester) async {
    final api = FakeSystemApi(role: 'member');
    await _show(tester, SystemView(api: api));
    expect(find.text('Swap file'), findsOneWidget);
    expect(find.text('new_kind'), findsOneWidget);
    expect(find.text('Docker leftovers'), findsOneWidget);
    expect(find.text('50.0 GB of the drive is not in use'), findsOneWidget);
    expect(find.text('Test CPU · 2 cores'), findsOneWidget);
    expect(find.text('192.0.2.10'), findsOneWidget);
    await _tap(tester, find.text('Docker leftovers'));
    expect(find.text('Build cache · 2.0 GB'), findsOneWidget);
    await _tap(tester, find.text('How to fix').first);
    expect(find.textContaining('lvextend'), findsOneWidget);
  });

  for (final width in [320.0, 1200.0]) {
    for (final brightness in Brightness.values) {
      testWidgets('system and tasks fit $width px, ${brightness.name}', (tester) async {
        final api = FakeSystemApi();
        await _show(tester, SystemView(api: api), width: width, brightness: brightness);
        await _show(tester, TasksView(api: api), width: width, brightness: brightness);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('system states: old server, no scripts, outdated, stale', (tester) async {
    final api = FakeSystemApi()..system = const SystemInfo(supported: false);
    await _show(tester, SystemView(api: api));
    expect(find.text('Update the server'), findsOneWidget);

    api.system = const SystemInfo();
    await _show(tester, SystemView(key: UniqueKey(), api: api));
    expect(find.text('Server scripts are not installed'), findsOneWidget);

    api.system = _info(
        outdated: true, updatedAt: DateTime.now().subtract(const Duration(minutes: 20)));
    await _show(tester, SystemView(key: UniqueKey(), api: api));
    expect(find.textContaining('out of date'), findsOneWidget);
    expect(find.text('Stale'), findsOneWidget);

    api.system = SystemInfo(installed: true, updatedAt: DateTime.now());
    await _show(tester, SystemView(key: UniqueKey(), api: api));
    expect(find.textContaining('first drive scan'), findsOneWidget);
  });

  testWidgets('tasks: processes sort by CPU or memory', (tester) async {
    await _show(tester, TasksView(api: FakeSystemApi()));
    double top(String name) => tester.getTopLeft(find.text(name)).dy;
    expect(find.text('1 unit failed'), findsOneWidget);
    expect(top('builder'), lessThan(top('database')));
    await _tap(tester, find.text('Memory'));
    expect(top('database'), lessThan(top('builder')));
  });

  testWidgets('tasks: failed services first, with their log, and search', (tester) async {
    await _show(tester, TasksView(api: FakeSystemApi()));
    await _tap(tester, find.text('Services'));
    expect(tester.getTopLeft(find.text('web')).dy,
        lessThan(tester.getTopLeft(find.text('ssh')).dy));
    await _tap(tester, find.text('web'));
    expect(find.text('port in use'), findsOneWidget);
    await _tap(tester, find.text('Close'));
    await tester.enterText(find.byType(TextField), 'shell');
    await tester.pumpAndSettle();
    expect(find.text('ssh'), findsOneWidget);
    expect(find.text('web'), findsNothing);
  });

  testWidgets('tasks: scheduled jobs', (tester) async {
    await _show(tester, TasksView(api: FakeSystemApi()));
    await _tap(tester, find.text('Scheduled'));
    expect(find.text('backup'), findsOneWidget);
    expect(find.textContaining('OK '), findsOneWidget);
    expect(find.textContaining('Not run yet'), findsOneWidget);
    expect(find.text('logrotate'), findsOneWidget);
  });

  testWidgets('tasks states: agent off, no scripts, old server', (tester) async {
    final api = FakeSystemApi()..tasks = _tasks(installed: false);
    await _show(tester, TasksView(api: api));
    expect(find.text('The health agent is off'), findsOneWidget);
    await _tap(tester, find.text('Services'));
    expect(find.text('Server scripts are not installed'), findsOneWidget);

    api.tasks = const TasksInfo(supported: false);
    await _show(tester, TasksView(key: UniqueKey(), api: api));
    expect(find.text('Update the server'), findsOneWidget);
  });

  testWidgets('members do not see Tasks', (tester) async {
    await _show(tester, ServerScreen(api: FakeSystemApi(role: 'member')));
    expect(find.text('System'), findsOneWidget);
    expect(find.text('Tasks'), findsNothing);
  });

  testWidgets('the system drive in Health opens System', (tester) async {
    await _show(tester, ServerScreen(api: FakeSystemApi()));
    expect(find.text('Tasks'), findsOneWidget);
    await _tap(tester, find.text('40% used'));
    expect(find.text('This server'), findsOneWidget);
  });

  group('cleanup', () {
    testWidgets('defaults, confirm, then the request', (tester) async {
      final api = FakeSystemApi();
      await _show(tester, SystemView(api: api));
      // Docker leftovers and logs are ticked; the old-snaps option has nothing.
      expect(find.text('Clean selected · 2.5 GB'), findsOneWidget);
      expect(tester.widgetList<Checkbox>(find.byType(Checkbox)).map((c) => c.value), [true, true]);

      await _tap(tester, find.text('Clean selected · 2.5 GB'));
      expect(find.text('Clean up the system drive?'), findsOneWidget);
      expect(find.text('The next server rebuild is slower.'), findsNWidgets(2));
      expect(find.textContaining('Docker volumes are not touched'), findsOneWidget);
      await _tap(tester, find.text('Cancel'));
      expect(api.started, isEmpty);

      await _tap(tester, find.text('Clean selected · 2.5 GB'));
      await _tap(tester, find.text('Clean · 2.5 GB'));
      expect(api.started, [
        ['docker_leftovers', 'logs']
      ]);
    });

    testWidgets('unticking changes the total, and nothing selected disables', (tester) async {
      final api = FakeSystemApi();
      await _show(tester, SystemView(api: api));
      await _tap(tester, find.byType(Checkbox).first);
      expect(find.text('Clean selected · 512 MB'), findsOneWidget);
      await _tap(tester, find.byType(Checkbox).last);
      final button = find.widgetWithText(FilledButton, 'Nothing selected');
      expect(tester.widget<FilledButton>(button).onPressed, isNull);
    });

    testWidgets('members see sizes but no controls', (tester) async {
      await _show(tester, SystemView(api: FakeSystemApi(role: 'member')));
      expect(find.byType(Checkbox), findsNothing);
      expect(find.text('Only an admin can clean up.'), findsOneWidget);
      expect(find.text('Scan now'), findsNothing);
    });

    testWidgets('a running cleanup shows progress and locks the buttons', (tester) async {
      final api = FakeSystemApi()
        ..system = _info(jobs: const [CleanupJob('j1', 'logs', 'requested')]);
      await _show(tester, SystemView(api: api), settle: false);
      expect(find.text('Cleaning…'), findsNWidgets(2)); // the row and the button
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Cleaning…')).onPressed, isNull);
      await tester.pumpWidget(const SizedBox()); // stop its refresh timer
    });

    testWidgets('a result is shown, a failure can be retried', (tester) async {
      final api = FakeSystemApi()
        ..system = _info(jobs: [
          CleanupJob('j1', 'docker_leftovers', 'succeeded',
              freedBytes: _gb, finishedAt: DateTime.now().subtract(const Duration(minutes: 1))),
          const CleanupJob('j2', 'logs', 'failed', detail: 'journalctl failed'),
        ]);
      await _show(tester, SystemView(api: api));
      expect(find.text('Freed 1.0 GB'), findsOneWidget);
      expect(find.text('journalctl failed'), findsOneWidget);
      await _tap(tester, find.text('Retry'));
      expect(api.started, [
        ['logs']
      ]);
    });

    testWidgets('history lists what was done and by whom', (tester) async {
      final api = FakeSystemApi()
        ..system = _info(jobs: [
          CleanupJob('j1', 'logs', 'succeeded',
              actor: 'Sam', freedBytes: _gb ~/ 2, createdAt: DateTime(2026, 12, 18),
              finishedAt: DateTime(2026, 12, 18)),
        ]);
      await _show(tester, SystemView(api: api));
      await _tap(tester, find.text('History'));
      expect(find.text('18 Dec 2026 · Sam · freed 512 MB'), findsOneWidget);
    });

    testWidgets('scan now, and a refusal from the server is explained', (tester) async {
      final api = FakeSystemApi()
        ..startError = const ApiException(409, 'conflict', 'That cleanup is already running');
      await _show(tester, SystemView(api: api));
      await _tap(tester, find.text('Scan now'));
      expect(api.started, [
        ['scan']
      ]);
      expect(find.text('That cleanup is already running'), findsOneWidget);
    });
  });
}
