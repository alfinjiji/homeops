import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'features/bills_screen.dart';
import 'features/dashboard_screen.dart';
import 'features/grocery_screen.dart';
import 'features/login_screen.dart';
import 'features/notes_screen.dart';
import 'features/profile_screen.dart';
import 'features/reminders_screen.dart';
import 'features/server_screen.dart';
import 'features/settings_screen.dart';
import 'features/shopping_screen.dart';
import 'features/update_banner.dart';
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
  final _navigator = GlobalKey<NavigatorState>();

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
      if (data is Map &&
          data['api_base_url'] is String &&
          data['api_base_url'].isNotEmpty) {
        baseUrl = data['api_base_url'] as String;
      }
    } catch (_) {}
    _api = _watch(ApiClient(baseUrl: baseUrl, cache: _cache));
    return _api!.restoreSession();
  }

  ApiClient _watch(ApiClient client) {
    client.sessionExpired.addListener(() {
      if (!client.sessionExpired.value || !mounted) return;
      // Close any dialog before swapping to the login screen.
      _navigator.currentState?.popUntil((route) => route.isFirst);
      setState(() {
        _session = Future.value(false);
      });
    });
    return client;
  }

  Future<void> _onBaseUrlChanged(String url) async {
    await _cache.save('settings', {'api_base_url': url});
    final client = _watch(ApiClient(baseUrl: url, cache: _cache));
    // Tokens belong to the previous server; drop them so the login screen
    // (not an error shell) is what the user lands on. Cached data is cleared
    // at the next login if the server or account differs.
    await client.tokens.clear();
    if (!mounted) return;
    _navigator.currentState?.popUntil((route) => route.isFirst);
    setState(() {
      _api = client;
      _session = _api!.restoreSession();
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'HomeOps',
      navigatorKey: _navigator,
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
              onLoggedIn: () => setState(() {
                _session = Future.value(true);
              }),
              onBaseUrlChanged: _onBaseUrlChanged,
            );
          }
          return AppShell(
            api: api,
            notifications: _notifications,
            onLogout: () => setState(() {
              _session = _api!.restoreSession();
            }),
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
  String? _profileName;
  String? _profileEmail;
  String? _profileRole;
  UpdateInfo? _updateInfo;
  String? _currentVersion;
  bool _updateDismissed = false;

  @override
  void initState() {
    super.initState();
    // Send changes queued while offline as soon as the app opens.
    widget.api.flushQueue().catchError((_) => 0);
    _loadBadge();
    _checkForUpdates();
    _loadProfile();
  }

  Future<void> _loadProfile() async {
    try {
      final p = await widget.api.getProfile();
      if (mounted) {
        setState(() {
          _profileName = p.displayName;
          _profileEmail = p.email;
          _profileRole = p.primaryRole;
        });
      }
    } catch (_) {
      if (mounted && widget.api.userEmail != null) {
        setState(() {
          _profileEmail = widget.api.userEmail;
          _profileName = widget.api.userEmail;
          _profileRole = widget.api.userRole;
        });
      }
    }
  }

  String get _avatarInitials {
    final source = (_profileName ?? _profileEmail ?? '?').trim();
    if (source.isEmpty) return '?';
    final parts = source
        .split(RegExp(r'\s+'))
        .where((p) => p.isNotEmpty)
        .toList();
    if (parts.isEmpty) return '?';
    if (parts.length == 1) return parts.first[0].toUpperCase();
    return (parts.first[0] + parts.last[0]).toUpperCase();
  }

  Future<void> _endSession() async {
    await widget.api.logout();
    widget.onLogout();
  }

  Future<void> _checkForUpdates() async {
    try {
      final current =
          widget.appVersionOverride ??
          (await PackageInfo.fromPlatform()).version;
      final info = widget.updateCheck != null
          ? await widget.updateCheck!(current)
          : await checkForUpdateThrottled(current, cache: widget.api.cache);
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
        return RemindersScreen(api: widget.api, onChanged: _loadBadge);
      case AppScreen.server:
        return ServerScreen(api: widget.api);
      case AppScreen.notes:
        return NotesScreen(api: widget.api);
      case AppScreen.profile:
        return ProfileScreen(
          api: widget.api,
          updateInfo: _updateInfo,
          currentVersion: _currentVersion,
          onSessionEnded: _endSession,
          onProfileUpdated: _loadProfile,
        );
      case AppScreen.settings:
        return SettingsScreen(
          api: widget.api,
          onLogout: widget.onLogout,
          onBaseUrlChanged: widget.onBaseUrlChanged,
        );
    }
  }

  Widget _destIcon(AppScreen s) {
    if (s == AppScreen.reminders && _reminderBadge > 0) {
      return Badge(label: Text('$_reminderBadge'), child: Icon(s.icon));
    }
    return Icon(s.icon);
  }

  static const _phoneScreens = [
    AppScreen.dashboard,
    AppScreen.bills,
    AppScreen.grocery,
    AppScreen.shopping,
    AppScreen.reminders,
  ];

  /// Where "back" leads from a screen that is not a top-level tab.
  AppScreen? get _parent => switch (_screen) {
    AppScreen.billDetail => AppScreen.bills,
    AppScreen.server ||
    AppScreen.notes ||
    AppScreen.settings ||
    AppScreen.profile => AppScreen.dashboard,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final isDesktop = width >= kWideBreakpoint;
    final scheme = Theme.of(context).colorScheme;
    final body = Column(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: widget.api.offline,
          builder: (context, offline, _) => offline
              ? Container(
                  width: double.infinity,
                  color: context.colors.warning.withValues(alpha: 0.12),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 8,
                  ),
                  child: Row(
                    children: [
                      Icon(
                        Icons.wifi_off,
                        size: 16,
                        color: context.colors.warning,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'Offline — showing cached data. Stock changes will queue and sync.',
                          style: TextStyle(fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                )
              : const SizedBox.shrink(),
        ),
        if (_updateInfo != null && !_updateDismissed)
          UpdateBanner(
            info: _updateInfo!,
            currentVersion: _currentVersion,
            onDismiss: () => setState(() => _updateDismissed = true),
          ),
        Expanded(child: _body(_screen)),
      ],
    );

    final Widget shell;
    if (!isDesktop) {
      final tab = _screen == AppScreen.billDetail ? AppScreen.bills : _screen;
      final tabIndex = _phoneScreens.indexOf(tab);
      shell = Scaffold(
        appBar: AppBar(
          leading: _parent != null
              ? IconButton(
                  icon: const Icon(Icons.arrow_back),
                  tooltip: 'Back',
                  onPressed: () => _go(_parent!),
                )
              : null,
          title: const Text('HomeOps'),
          actions: [
            // Once the banner is dismissed, the icon keeps the update
            // reachable.
            if (_updateInfo != null && _updateDismissed)
              IconButton(
                icon: const Badge(
                  smallSize: 9,
                  child: Icon(Icons.system_update_outlined),
                ),
                tooltip: 'Update available',
                onPressed: () => showUpdateFlow(context, _updateInfo!),
              ),
            PopupMenuButton<AppScreen>(
              icon: const Icon(Icons.grid_view_outlined),
              tooltip: 'More',
              onSelected: _go,
              itemBuilder: (_) => [
                for (final s in const [
                  AppScreen.server,
                  AppScreen.notes,
                  AppScreen.settings,
                ])
                  PopupMenuItem(
                    value: s,
                    child: Row(
                      children: [
                        Icon(s.icon, size: 20, color: scheme.onSurfaceVariant),
                        const SizedBox(width: 12),
                        Text(s.label),
                      ],
                    ),
                  ),
              ],
            ),
            IconButton(
              icon: _Avatar(initials: _avatarInitials, radius: 15),
              tooltip: 'Profile',
              onPressed: () => _go(AppScreen.profile),
            ),
            const SizedBox(width: 4),
          ],
        ),
        body: body,
        // Secondary pages use the back button; showing the tab bar there
        // would highlight a tab the user is not on.
        bottomNavigationBar: tabIndex < 0
            ? null
            : DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: scheme.outlineVariant)),
                ),
                child: NavigationBar(
                  selectedIndex: tabIndex,
                  onDestinationSelected: (i) => _go(_phoneScreens[i]),
                  destinations: [
                    for (final s in _phoneScreens)
                      NavigationDestination(icon: _destIcon(s), label: s.label),
                  ],
                ),
              ),
      );
    } else {
      shell = Scaffold(
        body: Row(
          children: [
            _DesktopSidebar(
              extended: width >= 1100,
              selected: _screen,
              badge: _reminderBadge,
              updateInfo: _updateInfo,
              profileInitials: _avatarInitials,
              profileName: _profileName,
              profileEmail: _profileEmail,
              profileRole: _profileRole,
              onSelect: _go,
              onProfile: () => _go(AppScreen.profile),
              onUpdate: _updateInfo == null
                  ? null
                  : () => showUpdateFlow(context, _updateInfo!),
            ),
            const VerticalDivider(width: 1),
            Expanded(child: body),
          ],
        ),
      );
    }

    // The system back gesture walks up to the parent page before leaving.
    return PopScope(
      canPop: _parent == null,
      onPopInvokedWithResult: (didPop, _) {
        final parent = _parent;
        if (!didPop && parent != null) _go(parent);
      },
      child: shell,
    );
  }
}

class _Avatar extends StatelessWidget {
  final String initials;
  final double radius;
  const _Avatar({required this.initials, required this.radius});

  @override
  Widget build(BuildContext context) => CircleAvatar(
    radius: radius,
    backgroundColor: kLink,
    foregroundColor: Colors.white,
    child: Text(
      initials,
      style: TextStyle(fontSize: radius * 0.7, fontWeight: FontWeight.w700),
    ),
  );
}

/// Desktop sidebar: brand, grouped destinations, an update-available entry
/// (only when a newer release exists), and the signed-in user pinned at the
/// bottom — tapping it opens the profile. Collapses to icons below 1100px.
class _DesktopSidebar extends StatelessWidget {
  final bool extended;
  final AppScreen selected;
  final int badge;
  final UpdateInfo? updateInfo;
  final String profileInitials;
  final String? profileName;
  final String? profileEmail;
  final String? profileRole;
  final void Function(AppScreen) onSelect;
  final VoidCallback onProfile;
  final VoidCallback? onUpdate;

  const _DesktopSidebar({
    required this.extended,
    required this.selected,
    required this.badge,
    required this.updateInfo,
    required this.profileInitials,
    required this.profileName,
    required this.profileEmail,
    required this.profileRole,
    required this.onSelect,
    required this.onProfile,
    required this.onUpdate,
  });

  static const _household = [
    AppScreen.dashboard,
    AppScreen.bills,
    AppScreen.grocery,
    AppScreen.shopping,
    AppScreen.reminders,
    AppScreen.notes,
  ];
  static const _system = [AppScreen.server, AppScreen.settings];

  Widget _item(BuildContext context, AppScreen s) {
    final active =
        (selected == AppScreen.billDetail ? AppScreen.bills : selected) == s;
    final color = active ? Colors.white : context.colors.muted;
    Widget icon = Icon(s.icon, size: 22, color: color);
    if (s == AppScreen.reminders && badge > 0) {
      icon = Badge(label: Text('$badge'), child: icon);
    }
    final tile = Material(
      color: active ? kLink : Colors.transparent,
      borderRadius: BorderRadius.circular(kControlRadius),
      child: InkWell(
        borderRadius: BorderRadius.circular(kControlRadius),
        onTap: () => onSelect(s),
        child: SizedBox(
          height: 42,
          child: Row(
            mainAxisAlignment: extended
                ? MainAxisAlignment.start
                : MainAxisAlignment.center,
            children: [
              if (extended) const SizedBox(width: 12),
              icon,
              if (extended) ...[
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    s.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontWeight: active ? FontWeight.w600 : FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    return Semantics(
      selected: active,
      button: true,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
        child: extended ? tile : Tooltip(message: s.label, child: tile),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final role = switch (profileRole) {
      'admin' => 'Admin',
      'member' => 'Member',
      _ => 'View profile',
    };
    return Material(
      color: scheme.surface,
      child: SizedBox(
        width: extended ? 240 : 76,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.fromLTRB(extended ? 24 : 0, 20, 0, 20),
              child: Row(
                mainAxisAlignment: extended
                    ? MainAxisAlignment.start
                    : MainAxisAlignment.center,
                children: [
                  const Icon(Icons.home_work_outlined, size: 26, color: kLink),
                  if (extended) ...[
                    const SizedBox(width: 10),
                    const Text(
                      'HomeOps',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            // Scrolls on short windows instead of overflowing.
            Expanded(
              child: ListView(
                padding: EdgeInsets.zero,
                children: [
                  for (final s in _household) _item(context, s),
                  const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                    child: Divider(),
                  ),
                  for (final s in _system) _item(context, s),
                ],
              ),
            ),
            if (updateInfo != null && onUpdate != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Material(
                  color: scheme.primaryContainer,
                  borderRadius: BorderRadius.circular(kControlRadius),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(kControlRadius),
                    onTap: onUpdate,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: extended
                          ? Row(
                              children: [
                                Icon(
                                  Icons.system_update_outlined,
                                  color: scheme.onPrimaryContainer,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'Update available',
                                        style: TextStyle(
                                          fontWeight: FontWeight.w600,
                                          color: scheme.onPrimaryContainer,
                                        ),
                                      ),
                                      Text(
                                        updateInfo!.tag,
                                        style: TextStyle(
                                          fontSize: 12,
                                          color: scheme.onPrimaryContainer,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            )
                          : Icon(
                              Icons.system_update_outlined,
                              color: scheme.onPrimaryContainer,
                            ),
                    ),
                  ),
                ),
              ),
            const Divider(),
            InkWell(
              onTap: onProfile,
              child: Container(
                color: selected == AppScreen.profile
                    ? scheme.surfaceContainerHighest
                    : null,
                padding: const EdgeInsets.fromLTRB(16, 12, 12, 14),
                child: extended
                    ? Row(
                        children: [
                          _Avatar(initials: profileInitials, radius: 18),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  profileName ?? profileEmail ?? 'Profile',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                Text(
                                  role,
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: context.colors.muted,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Icon(
                            Icons.chevron_right,
                            size: 18,
                            color: context.colors.muted,
                          ),
                        ],
                      )
                    : Tooltip(
                        message: 'Profile',
                        child: Center(
                          child: _Avatar(initials: profileInitials, radius: 18),
                        ),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
