import 'package:battery_plus/battery_plus.dart';
import 'package:connectivity_plus/connectivity_plus.dart';

import 'sync_models.dart';

/// What the device is doing right now, as far as sync policy cares.
class DeviceState {
  final NetworkKind network;
  final bool charging;
  const DeviceState(this.network, this.charging);
}

abstract class DeviceConditions {
  Future<DeviceState> read();

  /// Emits whenever connectivity changes (to trigger a fresh route check).
  Stream<void> get changes;
}

class PluginDeviceConditions implements DeviceConditions {
  final Connectivity _conn = Connectivity();
  final Battery _battery = Battery();

  @override
  Future<DeviceState> read() async {
    NetworkKind kind;
    try {
      final r = await _conn.checkConnectivity();
      if (r.contains(ConnectivityResult.wifi) || r.contains(ConnectivityResult.ethernet)) {
        kind = NetworkKind.wifi;
      } else if (r.contains(ConnectivityResult.mobile)) {
        kind = NetworkKind.mobile;
      } else if (r.contains(ConnectivityResult.none) || r.isEmpty) {
        kind = NetworkKind.none;
      } else {
        kind = NetworkKind.other; // VPN, bluetooth…
      }
    } catch (_) {
      kind = NetworkKind.other;
    }
    var charging = true; // desktops without a battery count as plugged in
    try {
      final s = await _battery.batteryState;
      charging = s == BatteryState.charging || s == BatteryState.full || s == BatteryState.unknown;
    } catch (_) {}
    return DeviceState(kind, charging);
  }

  @override
  Stream<void> get changes => _conn.onConnectivityChanged.map((_) {});
}
