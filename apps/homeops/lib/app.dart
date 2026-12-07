import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import 'features/bills_screen.dart';
import 'features/dashboard_screen.dart';
import 'features/grocery_screen.dart';
import 'features/login_screen.dart';
import 'features/notes_screen.dart';
import 'features/reminders_screen.dart';
import 'features/server_screen.dart';
import 'features/settings_screen.dart';
import 'features/shopping_screen.dart';
import 'src/api_client.dart';
import 'src/cache_store.dart';
import 'src/local_notifications.dart';
import 'src/nav.dart';
import 'src/theme.dart';
import 'src/update_check.dart';

const _defaultBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://127.0.0.1:8080',
);

/// Root: resolves the stored server URL, restores the session, then shows
/// either Login or the app shell.
class HomeOpsRoot extends StatefulWidget {
  const HomeOpsRoot({super.key});

  @override
  State<HomeOpsRoot> createState() => _HomeOpsRootState();
}

class _HomeOpsRootState extends State<HomeOpsRoot> {
  final OfflineCache _cache = OfflineCache();
  late final LocalNotifications _notifications = LocalNotifications();
  ApiClient? _api;
  late Future<bool> _session;

  @override
  void initState() {
    super.initState();
    _session = _init();
  }

  Future<bool> _init() async {
    var baseUrl = _defaultBaseUrl;
    try {
      final saved = await _cache.read('settings');
      final data = saved?.data;
      if (data is Map && data['api_base_url'] is String && data['api_base_url'].isNotEmpty) {
        baseUrl = data['api_base_url'] as String;
      }
    } catch (_) {}
    _api = ApiClient(baseUrl: baseUrl, cache: _cache);
    return _api!.restoreSession();
  }

  Future<void> _onBaseUrlChanged(String url) async {
    await _cache.save('settings', {'api_base_url': url});
    final client = ApiClient(baseUrl: url, cache: _cache);
    // Tokens belong to the previous server; drop them so the login screen
    // (not an error shell) is what the user lands on.
    await client.tokens.clear();
    if (!mounted) return;
    setState(() {
      _api = client;
      _session = _api!.restoreSession();
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HomeOps',
      theme: buildHomeOpsTheme(Brightness.light),
      darkTheme: buildHomeOpsTheme(Brightness.dark),
      themeMode: ThemeMode.system,
      debugShowCheckedModeBanner: false,
      home: FutureBuilder<bool>(
        future: _session,
        builder: (context, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Scaffold(
              body: Center(child: CircularProgressIndicator()),
            );
          }
          final api = _api!;
          if (snap.data != true) {
            return LoginScreen(
              api: api,
              onLoggedIn: () => setState(() => _session = Future.value(true)),
              onBaseUrlChanged: _onBaseUrlChanged,
            );
          }
          return AppShell(
            api: api,
            notifications: _notifications,
            onLogout: () => setState(() => _session = _api!.restoreSession()),
            onBaseUrlChanged: _onBaseUrlChanged,
          );
        },
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  final ApiClient api;
  final LocalNotifications notifications;
  final VoidCallback onLogout;
  final void Function(String newBaseUrl) onBaseUrlChanged;

  /// Test overrides for the startup update check; null = real checker +
  /// PackageInfo version.
  final Future<UpdateInfo?> Function(String currentVersion)? updateCheck;
  final String? appVersionOverride;

  const AppShell({
    super.key,
    required this.api,
    required this.notifications,
    required this.onLogout,
    required this.onBaseUrlChanged,
    this.updateCheck,
    this.appVersionOverride,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  AppScreen _screen = AppScreen.dashboard;
  String? _selectedBillId;
  int _reminderBadge = 0;
  UpdateInfo? _updateInfo;
  String? _currentVersion;
  bool _updateDismissed = false;

  static const _railScreens = [
    AppScreen.dashboard,
    AppScreen.bills,
    AppScreen.grocery,
    AppScreen.shopping,
    AppScreen.reminders,
    AppScreen.server,
    AppScreen.notes,
    AppScreen.settings,
  ];

  @override
  void initState() {
    super.initState();
    _loadBadge();
    _checkForUpdates();
  }

  Future<void> _checkForUpdates() async {
    try {
      final current = widget.appVersionOverride ??
          (await PackageInfo.fromPlatform()).version;
      final check = widget.updateCheck ?? UpdateChecker().checkLatest;
      final info = await check(current);
      if (mounted && info != null) {
        setState(() {
          _currentVersion = current;
          _updateInfo = info;
        });
      }
    } catch (_) {
      // Update-check is best-effort; never block or error the app.
    }
  }

  Widget _updateBanner() {
    final info = _updateInfo!;
    return Container(
      width: double.infinity,
      color: Theme.of(context).colorScheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Row(
        children: [
          const Icon(Icons.system_update_outlined),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('HomeOps ${info.tag} is available',
                    style: const TextStyle(fontWeight: FontWeight.w600)),
                Text(
                  'You have ${_currentVersion ?? ''}. View the release to install the update.',
                  style: const TextStyle(fontSize: 13),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: () =>
                launchUrl(Uri.parse(info.htmlUrl), mode: LaunchMode.externalApplication),
            child: const Text('View release'),
          ),
          IconButton(
            icon: const Icon(Icons.close),
            tooltip: 'Dismiss',
            onPressed: () => setState(() => _updateDismissed = true),
          ),
        ],
      ),
    );
  }

  Future<void> _loadBadge() async {
    try {
      final d = await widget.api.getDashboard();
      if (mounted) setState(() => _reminderBadge = d.count('open_reminders'));
    } catch (_) {}
  }

  void _go(AppScreen s) {
    setState(() => _screen = s);
    if (s == AppScreen.reminders) _loadBadge();
  }

  void _openBill(String billId) {
    setState(() {
      _selectedBillId = billId;
      _screen = AppScreen.billDetail;
    });
  }

  int get _navIndex {
    final s = _screen == AppScreen.billDetail ? AppScreen.bills : _screen;
    final i = _railScreens.indexOf(s);
    return i < 0 ? 0 : i;
  }

  Widget _body(AppScreen s) {
    switch (s) {
      case AppScreen.dashboard:
        return DashboardScreen(
          api: widget.api,
          notifications: widget.notifications,
          onGo: _go,
          onOpenBill: _openBill,
        );
      case AppScreen.bills:
        return BillsScreen(api: widget.api, onOpenBill: _openBill);
      case AppScreen.billDetail:
        final id = _selectedBillId;
        if (id == null) return const SizedBox.shrink();
        return BillDetailScreen(
          api: widget.api,
          billId: id,
          onBack: () => _go(AppScreen.bills),
        );
      case AppScreen.grocery:
        return GroceryScreen(api: widget.api);
      case AppScreen.shopping:
        return ShoppingScreen(api: widget.api);
      case AppScreen.reminders:
        return RemindersScreen(api: widget.api);
      case AppScreen.server:
        return ServerScreen(api: widget.api);
      case AppScreen.notes:
        return NotesScreen(api: widget.api);
      case AppScreen.settings:
        return SettingsScreen(
          api: widget.api,
          onLogout: widget.onLogout,
          onBaseUrlChanged: widget.onBaseUrlChanged,
        );
    }
  }

  Widget _destIcon(AppScreen s) {
    final icon = switch (s) {
      AppScreen.dashboard => Icons.home_outlined,
      AppScreen.bills => Icons.receipt_long_outlined,
      AppScreen.grocery => Icons.kitchen_outlined,
      AppScreen.shopping => Icons.shopping_cart_outlined,
      AppScreen.reminders => Icons.notifications_outlined,
      AppScreen.server => Icons.dns_outlined,
      AppScreen.notes => Icons.note_alt_outlined,
      AppScreen.settings => Icons.settings_outlined,
      AppScreen.billDetail => Icons.receipt_long_outlined,
    };
    if (s == AppScreen.reminders && _reminderBadge > 0) {
      return Badge(label: Text('$_reminderBadge'), child: Icon(icon));
    }
    return Icon(icon);
  }

  String _label(AppScreen s) => switch (s) {
        AppScreen.dashboard => 'Home',
        AppScreen.bills => 'Bills',
        AppScreen.grocery => 'Grocery',
        AppScreen.shopping => 'List',
        AppScreen.reminders => 'Alerts',
        AppScreen.server => 'Server',
        AppScreen.notes => 'Notes',
        AppScreen.settings => 'Settings',
        AppScreen.billDetail => 'Bill',
      };

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final isDesktop = width >= 720;
    final body = Column(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: widget.api.offline,
          builder: (context, offline, _) => offline
              ? Container(
                  width: double.infinity,
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  child: const Text(
                    'Offline — showing cached data. Stock changes will queue and sync.',
                    style: TextStyle(fontSize: 13),
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (_updateInfo != null && !_updateDismissed) _updateBanner(),
        Expanded(child: _body(_screen)),
      ],
    );

    if (!isDesktop) {
      const phoneScreens = [
        AppScreen.dashboard,
        AppScreen.bills,
        AppScreen.grocery,
        AppScreen.shopping,
        AppScreen.reminders,
      ];
      final phoneIndex = phoneScreens.indexOf(
          _screen == AppScreen.billDetail ? AppScreen.bills : _screen);
      return Scaffold(
        appBar: AppBar(
          title: const Text('HomeOps'),
          actions: [
            IconButton(
              icon: const Icon(Icons.dns_outlined),
              tooltip: 'Server',
              onPressed: () => _go(AppScreen.server),
            ),
            IconButton(
              icon: const Icon(Icons.note_alt_outlined),
              tooltip: 'Notes',
              onPressed: () => _go(AppScreen.notes),
            ),
            IconButton(
              icon: const Icon(Icons.settings_outlined),
              tooltip: 'Settings',
              onPressed: () => _go(AppScreen.settings),
            ),
          ],
        ),
        body: body,
        bottomNavigationBar: NavigationBar(
          selectedIndex: phoneIndex < 0 ? 0 : phoneIndex,
          onDestinationSelected: (i) => _go(phoneScreens[i]),
          destinations: phoneScreens
              .map((s) => NavigationDestination(
                    icon: _destIcon(s),
                    label: _label(s),
                  ))
              .toList(),
        ),
      );
    }

    return Scaffold(
      body: Row(
        children: [
          NavigationRail(
            extended: width >= 1100,
            selectedIndex: _navIndex,
            onDestinationSelected: (i) => _go(_railScreens[i]),
            leading: const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Icon(Icons.home_work_outlined, size: 28),
            ),
            destinations: _railScreens
                .map((s) => NavigationRailDestination(
                      icon: _destIcon(s),
                      label: Text(_label(s)),
                    ))
                .toList(),
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ],
      ),
    );
  }
}
