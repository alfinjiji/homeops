/// Settings and the pure policy deciding when a sync may run.
library;

/// How the app currently reaches the server.
enum SyncRoute {
  /// Directly (home Wi-Fi/LAN, or any VPN the user already runs).
  lan,

  /// Through the built-in private tunnel (away from home).
  tunnel,

  /// Server not reachable.
  none,
}

enum NetworkKind { wifi, mobile, other, none }

class SyncSettings {
  final List<String> folders; // absolute paths
  final Set<String> disabled; // folders switched off
  final bool autoOnHome; // sync automatically on the home network
  final bool overInternet; // optional: sync through the tunnel
  final bool allowMobileData; // with overInternet: also on mobile data
  final bool onlyWhileCharging; // with overInternet
  final int dailyMobileCapMb;
  final bool freeUpSpace; // opt-in, off by default

  const SyncSettings({
    this.folders = const [],
    this.disabled = const {},
    this.autoOnHome = true,
    this.overInternet = false,
    this.allowMobileData = false,
    this.onlyWhileCharging = true,
    this.dailyMobileCapMb = 500,
    this.freeUpSpace = false,
  });

  List<String> get activeFolders => [for (final f in folders) if (!disabled.contains(f)) f];

  SyncSettings copyWith({
    List<String>? folders,
    Set<String>? disabled,
    bool? autoOnHome,
    bool? overInternet,
    bool? allowMobileData,
    bool? onlyWhileCharging,
    int? dailyMobileCapMb,
    bool? freeUpSpace,
  }) =>
      SyncSettings(
        folders: folders ?? this.folders,
        disabled: disabled ?? this.disabled,
        autoOnHome: autoOnHome ?? this.autoOnHome,
        overInternet: overInternet ?? this.overInternet,
        allowMobileData: allowMobileData ?? this.allowMobileData,
        onlyWhileCharging: onlyWhileCharging ?? this.onlyWhileCharging,
        dailyMobileCapMb: dailyMobileCapMb ?? this.dailyMobileCapMb,
        freeUpSpace: freeUpSpace ?? this.freeUpSpace,
      );

  Map<String, Object?> toJson() => {
        'folders': folders,
        'disabled': disabled.toList(),
        'auto_on_home': autoOnHome,
        'over_internet': overInternet,
        'allow_mobile_data': allowMobileData,
        'only_while_charging': onlyWhileCharging,
        'daily_mobile_cap_mb': dailyMobileCapMb,
        'free_up_space': freeUpSpace,
      };

  factory SyncSettings.fromJson(Object? j) {
    if (j is! Map) return const SyncSettings();
    bool b(String k, bool d) => j[k] is bool ? j[k] as bool : d;
    return SyncSettings(
      folders: [for (final f in (j['folders'] as List? ?? const [])) f.toString()],
      disabled: {for (final f in (j['disabled'] as List? ?? const [])) f.toString()},
      autoOnHome: b('auto_on_home', true),
      overInternet: b('over_internet', false),
      allowMobileData: b('allow_mobile_data', false),
      onlyWhileCharging: b('only_while_charging', true),
      dailyMobileCapMb: j['daily_mobile_cap_mb'] is int ? j['daily_mobile_cap_mb'] as int : 500,
      freeUpSpace: b('free_up_space', false),
    );
  }
}

class SyncDecision {
  final bool allowed;
  final String reason; // shown to the user when not allowed
  const SyncDecision.allow() : allowed = true, reason = '';
  const SyncDecision.block(this.reason) : allowed = false;
}

/// May a sync run right now?
///
/// * [manual] is "Sync now": it ignores the automatic switches (the user is
///   explicitly asking) but never an unreachable server.
/// * On the home route, automatic sync follows [SyncSettings.autoOnHome].
/// * Through the tunnel it is opt-in ([SyncSettings.overInternet]) and honours
///   the mobile-data, charging and daily-cap options.
SyncDecision decideSync({
  required SyncSettings settings,
  required SyncRoute route,
  required NetworkKind network,
  required bool charging,
  required int mobileBytesToday,
  bool manual = false,
}) {
  if (route == SyncRoute.none || network == NetworkKind.none) {
    return const SyncDecision.block('Home server is not reachable right now');
  }
  if (settings.activeFolders.isEmpty) {
    return const SyncDecision.block('No folders are selected for backup');
  }
  if (route == SyncRoute.lan) {
    if (!manual && !settings.autoOnHome) {
      return const SyncDecision.block('Automatic sync on home Wi-Fi is off');
    }
    return const SyncDecision.allow();
  }
  // tunnel
  if (!manual && !settings.overInternet) {
    return const SyncDecision.block('Sync over the internet is off');
  }
  if (!manual) {
    if (network == NetworkKind.mobile && !settings.allowMobileData) {
      return const SyncDecision.block('Waiting for Wi-Fi (mobile data is not allowed)');
    }
    if (settings.onlyWhileCharging && !charging) {
      return const SyncDecision.block('Waiting for the charger');
    }
  }
  if (network == NetworkKind.mobile && mobileBytesToday >= settings.dailyMobileCapMb * 1024 * 1024) {
    return const SyncDecision.block('Daily mobile-data limit reached');
  }
  return const SyncDecision.allow();
}
