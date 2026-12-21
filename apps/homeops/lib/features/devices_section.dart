import 'package:material_ui/material_ui.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models_media.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

/// Settings → Devices: lists paired devices, shows a pairing QR for a new one.
class DevicesSection extends StatefulWidget {
  final ApiClient api;
  const DevicesSection({super.key, required this.api});

  @override
  State<DevicesSection> createState() => _DevicesSectionState();
}

class _DevicesSectionState extends State<DevicesSection> {
  late Future<List<DeviceInfo>> _future = widget.api.getDevices(all: widget.api.userRole == 'admin');

  void _reload() => setState(() => _future = widget.api.getDevices(all: widget.api.userRole == 'admin'));

  Future<void> _add() async {
    try {
      final offer = await widget.api.createPairing();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('Add a device'),
          content: DialogBody(
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              Container(
                color: Colors.white,
                padding: const EdgeInsets.all(8),
                child: QrImageView(key: const ValueKey('pairing-qr'), data: offer.qrPayload, size: 220),
              ),
              const SizedBox(height: 12),
              Text('Scan this on the new device. Single use, expires ${formatDate(offer.expiresAt.toLocal())}.', style: context.caption),
              const SizedBox(height: 8),
              SelectableText(offer.qrPayload, key: const ValueKey('pairing-text'), maxLines: 2, style: context.caption),
              if (!offer.tailnetEnabled)
                Text('Away-from-home access is not set up on this server, so the device will only work on your home network.', style: TextStyle(color: context.colors.warning, fontSize: 13)),
            ]),
          ),
          actions: [TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Done'))],
        ),
      );
      _reload();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(friendlyError(e))));
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      const SectionLabel('Devices'),
      FutureBuilder<List<DeviceInfo>>(
        future: _future,
        builder: (context, snap) {
          final devices = snap.data ?? const <DeviceInfo>[];
          return GroupCard(children: [
            if (snap.connectionState != ConnectionState.done)
              const Padding(padding: EdgeInsets.all(16), child: BusyIndicator())
            else if (devices.isEmpty)
              const ListTile(title: Text('No paired devices'), subtitle: Text('Devices you pair appear here.')),
            for (final d in devices)
              ListTile(
                leading: IconBadge(d.platform == 'android' || d.platform == 'ios' ? Icons.smartphone : Icons.computer),
                title: Text(d.name),
                subtitle: Text([
                  if (d.userName != null) d.userName!,
                  d.lastSeenAt == null ? 'never seen' : 'seen ${formatDate(d.lastSeenAt!.toLocal())}',
                ].join(' · '), style: context.caption),
                trailing: IconButton(
                  tooltip: 'Revoke',
                  icon: const Icon(Icons.link_off),
                  onPressed: () async {
                    final ok = await confirmDialog(context,
                        title: 'Revoke ${d.name}?',
                        message: 'It is signed out and can no longer reach your server.',
                        actionLabel: 'Revoke');
                    if (!ok) return;
                    try {
                      await widget.api.revokeDevice(d.id);
                    } catch (_) {}
                    _reload();
                  },
                ),
              ),
            ListTile(
              key: const ValueKey('add-device'),
              leading: const Icon(Icons.add),
              title: const Text('Add device'),
              subtitle: Text('Show a QR code for a phone or computer', style: context.caption),
              onTap: _add,
            ),
          ]);
        },
      ),
    ]);
  }
}
