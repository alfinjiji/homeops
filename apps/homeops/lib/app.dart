import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'features/bills_screen.dart';
import 'features/dashboard_screen.dart';
import 'features/gallery_screen.dart';
import 'features/grocery_screen.dart';
import 'features/login_screen.dart';
import 'features/more_screen.dart';
import 'features/notes_screen.dart';
import 'features/profile_screen.dart';
import 'features/reminders_screen.dart';
import 'features/server_screen.dart';
import 'features/settings_screen.dart';
import 'features/shopping_screen.dart';
import 'features/sync_screen.dart';
import 'features/utilities_screen.dart';
import 'features/update_banner.dart';
import 'src/api_client.dart';
import 'src/cache_store.dart';
import 'src/local_notifications.dart';
import 'src/nav.dart';
import 'src/sync/device_conditions.dart';
import 'src/sync/local_media.dart';
import 'src/sync/net_bridge.dart';
import 'src/sync/sync_controller.dart';
import 'src/sync/sync_models.dart';
import 'src/theme.dart';
import 'src/widgets.dart' show friendlyError;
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

const Object _keep = Object();

class _HomeOpsRootState extends State<HomeOpsRoot> {
  final OfflineCache _cache = OfflineCache();
  late final LocalNotifications _notifications = LocalNotifications();
  ApiClient? _api;
  SyncController? _sync;
  RouteResolver? _resolver;
  StreamSubscription<void>? _netSub;
  late Future<bool> _session;
  final _navigator = GlobalKey<NavigatorState>();

  @override
  void initState() {
    super.initState();
    _session = _init();
  }

  Future<bool> _init() async {
    // The web app is served by the server it talks to.
    var baseUrl = kIsWeb ? Uri.base.origin : _defaultBaseUrl;
    try {
      final saved = await _cache.read('settings');
      final data = saved?.data;
      if (!kIsWeb &&
          data is Map &&
          data['api_base_url'] is String &&
          data['api_base_url'].isNotEmpty) {
        baseUrl = data['api_base_url'] as String;
      }
    } catch (_) {}
    final api = _api = _watch(ApiClient(baseUrl: baseUrl, cache: _cache));
    await _setUpRoute(api);
    final ok = await api.restoreSession();
    if (ok) unawaited(_learnConnection(api));
    return ok;
  }

  Future<Map<String, Object?>> _settings() async {
    final d = (await _cache.read('settings'))?.data;
    return d is Map ? d.cast<String, Object?>() : <String, Object?>{};
  }

  Future<void> _saveSettings({String? url, Object? away = _keep}) async {
    final m = await _settings();
    if (url != null) m['api_base_url'] = url;
    if (!identical(away, _keep)) m['away_url'] = away;
    await _cache.save('settings', m);
  }

  /// Asks the server where it can be reached from away, so a signed-in app
  /// (even one set up with only the home address) learns it by itself.
  Future<void> _learnConnection(ApiClient api) async {
    try {
      final c = await api.getConnectionInfo();
      if (c.tailnetHost.isEmpty || c.tailnetHost.contains('<')) return;
      final info = PairingInfo(code: '', lanUrl: c.lanUrl, tailnetHost: c.tailnetHost);
      await _cache.save('pairing', info.toStored());
      if (_api == api) {
        _resolver?.pairing = info;
        await _resolver?.resolve();
      }
    } catch (_) {
      // Not reachable right now, or an older server: nothing to learn.
    }
  }

  Future<void> _onAwayUrlChanged(String url) async {
    await _saveSettings(away: url.isEmpty ? null : url);
    _resolver?.awayOverride = url;
    await _resolver?.resolve();
  }

  /// Wires the home/tunnel route chooser (and the sync controller on top of
  /// it) to [api]. Away from home the tunnel is started on demand.
  Future<void> _setUpRoute(ApiClient api, {PairingInfo? fresh}) async {
    _netSub?.cancel();
    _sync?.dispose();
    final stored = PairingInfo.fromStored((await _cache.read('pairing'))?.data);
    NetBridge bridge = const UnavailableNetBridge();
    try {
      final dir = await getApplicationSupportDirectory();
      final state = '${dir.path}${Platform.pathSeparator}tailnet';
      if (Platform.isAndroid) {
        final b = AndroidNetBridge(stateDir: state);
        await b.init();
        bridge = b;
      } else {
        bridge = ProcessNetBridge.bundled(state) ?? bridge;
      }
    } catch (_) {}
    final resolver = RouteResolver(api: api, bridge: bridge, deviceName: _deviceName());
    if (fresh != null) {
      resolver.adoptPairing(fresh);
    } else if (stored != null) {
      resolver.pairing = stored;
    }
    final away = (await _settings())['away_url'];
    if (away is String) resolver.awayOverride = away;
    api.onUnreachable = resolver.recover;
    _resolver = resolver;
    final conditions = PluginDeviceConditions();
    _sync = SyncController(
      api: api,
      source: const DirectoryMediaSource(),
      conditions: conditions,
      cache: _cache,
      resolver: resolver,
    );
    await resolver.resolve();
    _netSub = conditions.changes.listen((_) => resolver.resolve());
  }

  String _deviceName() {
    try {
      return Platform.localHostname;
    } catch (_) {
      return 'HomeOps device';
    }
  }

  /// Pairing from a QR code: point the app at the server in the code, join
  /// (through the tunnel when not at home) and open a session. Returns an
  /// error message or null.
  Future<String?> _pair(PairingInfo info) async {
    final url = info.lanUrl.isNotEmpty ? info.lanUrl : _api!.baseUrl;
    final api = _watch(ApiClient(baseUrl: url, cache: _cache));
    await _setUpRoute(api, fresh: info);
    if (_resolver!.route.value == SyncRoute.none) {
      return 'Could not reach the server. Join your home Wi-Fi, or check that away-from-home access is set up.';
    }
    try {
      await api.pairDevice(
        code: info.code,
        deviceName: _deviceName(),
        platform: Platform.operatingSystem,
      );
    } catch (e) {
      return friendlyError(e);
    }
    await _saveSettings(url: url);
    await _cache.save('pairing', info.toStored());
    if (mounted) {
      setState(() {
        _api = api;
        _session = Future.value(true);
      });
    }
    return null;
  }

  @override
  void dispose() {
    _netSub?.cancel();
    _sync?.dispose();
    super.dispose();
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
    await _saveSettings(url: url);
    final client = _watch(ApiClient(baseUrl: url, cache: _cache));
    await _cache.save('pairing', null); // a different server: forget the tunnel
    await _setUpRoute(client);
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
              onLoggedIn: () {
                unawaited(_learnConnection(api));
                setState(() {
                  _session = Future.value(true);
                });
              },
              onBaseUrlChanged: _onBaseUrlChanged,
              // Pairing sets up the private tunnel, which a browser cannot run.
              onPair: kIsWeb ? null : _pair,
            );
          }
          return AppShell(
            api: api,
            sync: _sync,
            notifications: _notifications,
            onLogout: () => setState(() {
              _session = _api!.restoreSession();
            }),
            onBaseUrlChanged: _onBaseUrlChanged,
            awayUrl: _resolver?.awayOverride,
            onAwayUrlChanged: _onAwayUrlChanged,
          );
        },
      ),
    );
  }
}

class AppShell extends StatefulWidget {
  final ApiClient api;
  final SyncController? sync;
  final LocalNotifications notifications;
  final VoidCallback onLogout;
  final void Function(String newBaseUrl) onBaseUrlChanged;

  /// Optional address to use away from home (Settings). Null = automatic.
  final String? awayUrl;
  final void Function(String url)? onAwayUrlChanged;

  /// Test overrides for the startup update check; null = real checker +
  /// PackageInfo version.
  final Future<UpdateInfo?> Function(String currentVersion)? updateCheck;
  final String? appVersionOverride;

  const AppShell({
    super.key,
    required this.api,
    this.sync,
    required this.notifications,
    required this.onLogout,
    required this.onBaseUrlChanged,
    this.awayUrl,
    this.onAwayUrlChanged,
    this.updateCheck,
    this.appVersionOverride,
  });

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  AppScreen _screen = AppScreen.dashboard;
  late final SyncController _sync = widget.sync ??
      SyncController(
        api: widget.api,
        source: const DirectoryMediaSource(),
        conditions: PluginDeviceConditions(),
        cache: widget.api.cache,
      );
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
    if (widget.sync != null) unawaited(_sync.start());
    _loadBadge();
    // The web app is always the version the server serves.
    if (!kIsWeb) _checkForUpdates();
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
      case AppScreen.utilities:
        return UtilitiesScreen(api: widget.api, onOpenBill: _openBill);
      case AppScreen.grocery:
        return GroceryScreen(api: widget.api);
      case AppScreen.shopping:
        return ShoppingScreen(api: widget.api);
      case AppScreen.reminders:
        return RemindersScreen(api: widget.api, onChanged: _loadBadge);
      case AppScreen.server:
        return ServerScreen(api: widget.api);
      case AppScreen.gallery:
        return GalleryScreen(api: widget.api, sync: _sync, onOpenSync: () => _go(AppScreen.sync));
      case AppScreen.sync:
        return SyncScreen(api: widget.api, sync: _sync);
      case AppScreen.more:
        return MoreScreen(onGo: _go, reminderBadge: _reminderBadge);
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
          awayUrl: widget.awayUrl,
          onAwayUrlChanged: widget.onAwayUrlChanged,
        );
    }
  }

  Widget _destIcon(AppScreen s) {
    if (s == AppScreen.more && _reminderBadge > 0) {
      return Badge(label: Text('$_reminderBadge'), child: Icon(s.icon));
    }
    return Icon(s.icon);
  }

  /// The five phone tabs. Everything else lives under More.
  static const _phoneScreens = [
    AppScreen.dashboard,
    AppScreen.bills,
    AppScreen.gallery,
    AppScreen.server,
    AppScreen.more,
  ];

  /// Where "back" leads from a screen that is not a top-level tab.
  AppScreen? get _parent => switch (_screen) {
    AppScreen.billDetail => AppScreen.bills,
    AppScreen.utilities ||
    AppScreen.grocery ||
    AppScreen.shopping ||
    AppScreen.reminders ||
    AppScreen.notes ||
    AppScreen.sync ||
    AppScreen.settings => AppScreen.more,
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
    AppScreen.utilities,
    AppScreen.grocery,
    AppScreen.shopping,
    AppScreen.reminders,
    AppScreen.notes,
  ];
  // A browser cannot back up folders, so the web app has no Sync.
  static const _media = [AppScreen.gallery, if (!kIsWeb) AppScreen.sync];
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
                  for (final s in _media) _item(context, s),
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
