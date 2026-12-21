import 'dart:async';

import 'package:flutter/foundation.dart';

import '../api_client.dart';
import '../cache_store.dart';
import 'device_conditions.dart';
import 'local_media.dart';
import 'net_bridge.dart';
import 'sync_engine.dart';
import 'sync_models.dart';

enum SyncPhase { idle, checking, syncing, paused, blocked }

/// Owns media-backup state for the UI: settings, route, progress and the
/// automatic triggers (app start, network change, a periodic check).
class SyncController extends ChangeNotifier {
  final ApiClient api;
  final OfflineCache? cache;
  final LocalMediaSource source;
  final DeviceConditions conditions;
  final RouteResolver? resolver;
  final Duration autoInterval;
  final DateTime Function() clock;

  SyncSettings settings = const SyncSettings();
  late final SyncStore store = SyncStore(cache);
  SyncPhase phase = SyncPhase.idle;
  String message = 'Not started';
  SyncProgress? progress;
  SyncSummary? lastSummary;
  DateTime? lastRunAt;
  SyncRoute route = SyncRoute.none;
  int pendingCount = 0;

  bool _cancel = false;
  bool _loaded = false;
  bool _disposed = false;
  StreamSubscription<void>? _netSub;
  Timer? _timer;

  SyncController({
    required this.api,
    required this.source,
    required this.conditions,
    this.cache,
    this.resolver,
    this.autoInterval = const Duration(minutes: 15),
    DateTime Function()? clock,
  }) : clock = clock ?? DateTime.now;

  bool get running => phase == SyncPhase.syncing || phase == SyncPhase.checking;

  /// Loads saved settings and starts the automatic triggers.
  Future<void> start({bool auto = true}) async {
    if (!_loaded) {
      final c = await cache?.read('sync_settings');
      settings = SyncSettings.fromJson(c?.data);
      await store.load();
      _loaded = true;
      _notify();
    }
    if (!auto) return;
    _netSub ??= conditions.changes.listen((_) => syncNow());
    _timer ??= Timer.periodic(autoInterval, (_) => syncNow());
    unawaited(syncNow());
  }

  Future<void> update(SyncSettings s) async {
    // Load saved state first so it cannot overwrite this change later.
    if (!_loaded) await start(auto: false);
    settings = s;
    await cache?.save('sync_settings', s.toJson());
    _notify();
  }

  Future<void> addFolder(String path) async {
    if (settings.folders.contains(path)) return;
    await update(settings.copyWith(folders: [...settings.folders, path]));
    unawaited(syncNow());
  }

  Future<void> removeFolder(String path) => update(settings.copyWith(
        folders: [for (final f in settings.folders) if (f != path) f],
        disabled: {...settings.disabled}..remove(path),
      ));

  Future<void> setFolderEnabled(String path, bool on) => update(settings.copyWith(
        disabled: on ? ({...settings.disabled}..remove(path)) : {...settings.disabled, path},
      ));

  void pause() {
    _cancel = true;
    phase = SyncPhase.paused;
    message = 'Paused';
    _notify();
  }

  void resume() {
    if (phase == SyncPhase.paused) {
      phase = SyncPhase.idle;
      unawaited(syncNow());
    }
  }

  /// Runs a sync if policy allows. [manual] = the user pressed "Sync now".
  Future<void> syncNow({bool manual = false}) async {
    if (running || (phase == SyncPhase.paused && !manual)) return;
    if (!_loaded) await start(auto: false);
    _cancel = false;
    phase = SyncPhase.checking;
    message = 'Checking connection…';
    _notify();
    try {
      route = resolver != null ? await resolver!.resolve() : await _probeDirect();
      final dev = await conditions.read();
      final d = decideSync(
        settings: settings,
        route: route,
        network: dev.network,
        charging: dev.charging,
        mobileBytesToday: store.mobileBytesFor(clock()),
        manual: manual,
      );
      if (!d.allowed) {
        phase = SyncPhase.blocked;
        message = d.reason;
        _notify();
        return;
      }
      phase = SyncPhase.syncing;
      unawaited(resolver?.bridge.keepAlive(true) ?? Future<void>.value());
      message = route == SyncRoute.tunnel ? 'Backing up over the internet' : 'Backing up on home network';
      _notify();
      final engine = SyncEngine(api, source, store);
      final onMobile = dev.network == NetworkKind.mobile;
      final summary = await engine.run(
        settings.activeFolders,
        onProgress: (p) {
          progress = p;
          _notify();
        },
        shouldContinue: () {
          if (_cancel || _disposed) return false;
          if (onMobile &&
              store.mobileBytesFor(clock()) >= settings.dailyMobileCapMb * 1024 * 1024) {
            return false;
          }
          return true;
        },
        onBytesSent: (n) {
          if (onMobile) store.addMobileBytes(n, clock());
        },
      );
      lastSummary = summary;
      lastRunAt = clock();
      progress = null;
      if (phase != SyncPhase.paused) {
        phase = SyncPhase.idle;
        message = summary.interrupted
            ? (summary.stopReason ?? 'Stopped')
            : summary.failed > 0
                ? '${summary.uploaded} backed up, ${summary.failed} failed'
                : summary.uploaded == 0 && summary.skipped == 0
                    ? 'Everything is backed up'
                    : 'Backed up ${summary.uploaded + summary.skipped} items';
      }
      await refreshPending();
      if (settings.freeUpSpace && !summary.interrupted) {
        // Opt-in only. Same verified path as the manual button.
        await freeUp();
      }
    } catch (e) {
      phase = SyncPhase.idle;
      message = 'Sync failed: $e';
    } finally {
      unawaited(resolver?.bridge.keepAlive(false) ?? Future<void>.value());
    }
    _notify();
  }

  Future<SyncRoute> _probeDirect() async {
    try {
      await api.ping();
      return SyncRoute.lan;
    } catch (_) {
      return SyncRoute.none;
    }
  }

  Future<void> refreshPending() async {
    try {
      pendingCount = (await SyncEngine(api, source, store).pending(settings.activeFolders)).length;
    } catch (_) {}
    _notify();
  }

  /// Local files whose backup the server confirms for this account.
  Future<List<LocalMedia>> reclaimable() =>
      SyncEngine(api, source, store).reclaimable(settings.folders);

  /// Deletes confirmed-backed-up files from this device. Returns how many.
  Future<int> freeUp([List<LocalMedia>? items]) async {
    final engine = SyncEngine(api, source, store);
    final list = items ?? await engine.reclaimable(settings.folders);
    return engine.freeUp(list);
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _cancel = true;
    _timer?.cancel();
    _netSub?.cancel();
    super.dispose();
  }
}
