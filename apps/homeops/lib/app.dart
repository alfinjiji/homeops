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
  String? _profileName;
  String? _profileEmail;
  String? _profileRole;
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
    final parts = source.split(RegExp(r'\s+')).where((p) => p.isNotEmpty).toList();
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
      final current = widget.appVersionOverride ??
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
        return RemindersScreen(api: widget.api);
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
    final icon = switch (s) {
      AppScreen.dashboard => Icons.home_outlined,
      AppScreen.bills => Icons.receipt_long_outlined,
      AppScreen.grocery => Icons.kitchen_outlined,
      AppScreen.shopping => Icons.shopping_cart_outlined,
      AppScreen.reminders => Icons.notifications_outlined,
      AppScreen.server => Icons.dns_outlined,
      AppScreen.notes => Icons.note_alt_outlined,
      AppScreen.settings => Icons.settings_outlined,
      AppScreen.profile => Icons.person_outline,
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
        AppScreen.profile => 'Profile',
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
        if (_updateInfo != null && !_updateDismissed)
          UpdateBanner(
            info: _updateInfo!,
            currentVersion: _currentVersion,
            onDismiss: () => setState(() => _updateDismissed = true),
          ),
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
            if (_updateInfo != null)
              IconButton(
                icon: Stack(
                  clipBehavior: Clip.none,
                  children: [
                    const Icon(Icons.system_update_outlined),
                    Positioned(
                      top: -2,
                      right: -2,
                      child: Container(
                        width: 9,
                        height: 9,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  ],
                ),
                tooltip: 'Update available',
                onPressed: () => showUpdateFlow(context, _updateInfo!),
              ),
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
            IconButton(
              icon: CircleAvatar(
                radius: 16,
                backgroundColor: kLink,
                foregroundColor: Colors.white,
                child: Text(_avatarInitials,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
              ),
              tooltip: 'Profile',
              onPressed: () => _go(AppScreen.profile),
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
          _DesktopSidebar(
            extended: width >= 1100,
            screens: _railScreens,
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
}

/// Desktop sidebar: destinations, an update-available entry (only when a
/// newer release exists), and the signed-in user's avatar pinned at the
/// bottom — tapping it opens the profile.
class _DesktopSidebar extends StatelessWidget {
  final bool extended;
  final List<AppScreen> screens;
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
    required this.screens,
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

  IconData _iconFor(AppScreen s) => switch (s) {
        AppScreen.dashboard => Icons.home_outlined,
        AppScreen.bills => Icons.receipt_long_outlined,
        AppScreen.grocery => Icons.kitchen_outlined,
        AppScreen.shopping => Icons.shopping_cart_outlined,
        AppScreen.reminders => Icons.notifications_outlined,
        AppScreen.server => Icons.dns_outlined,
        AppScreen.notes => Icons.note_alt_outlined,
        AppScreen.settings => Icons.settings_outlined,
        AppScreen.profile => Icons.person_outline,
        AppScreen.billDetail => Icons.receipt_long_outlined,
      };

  String _labelFor(AppScreen s) => switch (s) {
        AppScreen.dashboard => 'Home',
        AppScreen.bills => 'Bills',
        AppScreen.grocery => 'Grocery',
        AppScreen.shopping => 'List',
        AppScreen.reminders => 'Alerts',
        AppScreen.server => 'Server',
        AppScreen.notes => 'Notes',
        AppScreen.settings => 'Settings',
        AppScreen.profile => 'Profile',
        AppScreen.billDetail => 'Bill',
      };

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final effectiveSelected =
        selected == AppScreen.billDetail ? AppScreen.bills : selected;
    return Container(
      width: extended ? 248 : 84,
      color: scheme.surfaceContainerHighest,
      child: Column(
        children: [
          const SizedBox(height: 18),
          Icon(Icons.home_work_outlined, size: 28, color: scheme.onSurface),
          const SizedBox(height: 18),
          for (final s in screens)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(999),
                onTap: () => onSelect(s),
                child: Container(
                  padding: EdgeInsets.symmetric(
                      horizontal: extended ? 14 : 0, vertical: 10),
                  alignment: extended ? Alignment.centerLeft : Alignment.center,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: effectiveSelected == s ? kLink : null,
                  ),
                  child: Row(
                    mainAxisSize: extended ? MainAxisSize.max : MainAxisSize.min,
                    mainAxisAlignment: extended
                        ? MainAxisAlignment.start
                        : MainAxisAlignment.center,
                    children: [
                      if (s == AppScreen.reminders && badge > 0)
                        Badge(
                            label: Text('$badge'),
                            child: Icon(_iconFor(s),
                                color: effectiveSelected == s
                                    ? Colors.white
                                    : scheme.onSurfaceVariant))
                      else
                        Icon(_iconFor(s),
                            color: effectiveSelected == s
                                ? Colors.white
                                : scheme.onSurfaceVariant),
                      if (extended) ...[
                        const SizedBox(width: 12),
                        Text(_labelFor(s),
                            style: TextStyle(
                                color: effectiveSelected == s
                                    ? Colors.white
                                    : scheme.onSurfaceVariant,
                                fontWeight: effectiveSelected == s
                                    ? FontWeight.w600
                                    : FontWeight.w400)),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          const Spacer(),
          if (updateInfo != null && onUpdate != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 2),
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: onUpdate,
                child: Padding(
                  padding: const EdgeInsets.all(10),
                  child: extended
                      ? Row(
                          children: [
                            const Icon(Icons.system_update_outlined,
                                color: kLink),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Update available',
                                      style: TextStyle(
                                          fontWeight: FontWeight.w600)),
                                  Text(updateInfo!.tag,
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: scheme.onSurfaceVariant)),
                                ],
                              ),
                            ),
                          ],
                        )
                      : const Icon(Icons.system_update_outlined, color: kLink),
                ),
              ),
            ),
            const SizedBox(height: 4),
          ],
          const Divider(height: 1),
          InkWell(
            onTap: onProfile,
            child: Padding(
              padding: EdgeInsets.fromLTRB(extended ? 14 : 8, 12, 14, 16),
              child: extended
                  ? Row(
                      children: [
                        CircleAvatar(
                          radius: 20,
                          backgroundColor: kLink,
                          foregroundColor: Colors.white,
                          child: Text(profileInitials,
                              style: const TextStyle(
                                  fontSize: 13, fontWeight: FontWeight.w600)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(profileName ?? profileEmail ?? 'Profile',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              Text(
                                  profileRole == 'admin'
                                      ? 'Admin · tap for profile'
                                      : 'Tap for profile',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                      fontSize: 12,
                                      color: scheme.onSurfaceVariant)),
                            ],
                          ),
                        ),
                      ],
                    )
                  : Center(
                      child: CircleAvatar(
                        radius: 20,
                        backgroundColor: kLink,
                        foregroundColor: Colors.white,
                        child: Text(profileInitials,
                            style: const TextStyle(
                                fontSize: 13, fontWeight: FontWeight.w600)),
                      ),
                    ),
            ),
          ),
        ],
      ),
    );
  }
}
