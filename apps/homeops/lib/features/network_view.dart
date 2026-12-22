import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/live.dart';
import '../src/models_system.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'server_common.dart';

const enableCommand = 'cd infra && docker compose --profile anywhere up -d';

/// How the server stands on the private network, in words and one colour.
class RemoteStatus {
  final String label;
  final String headline;
  final String detail;
  final Color Function(AppColors) color;
  final IconData icon;
  const RemoteStatus(this.label, this.headline, this.detail, this.color, this.icon);
}

RemoteStatus remoteStatus(NetworkInfo n, DateTime now) {
  final server = n.server;
  final state = n.state;
  if (state == 'unknown') {
    return RemoteStatus(
      'Unknown',
      'Remote access did not answer',
      'The Tailscale container is there but gave no status. Its state is not known.',
      (c) => c.warning,
      Icons.help_outline,
    );
  }
  if (server == null || state == 'not running') {
    return RemoteStatus(
      'Off',
      'Remote access is off',
      'The Tailscale container is not running, so the app only works on your home network.',
      (c) => c.muted,
      Icons.public_off_outlined,
    );
  }
  if (state == 'Running' && server.online != false) {
    return RemoteStatus(
      'Online',
      'Reachable away from home',
      'Paired devices can connect to this server from anywhere.',
      (c) => c.success,
      Icons.public,
    );
  }
  final since = server.offlineSince;
  return RemoteStatus(
    'Offline',
    state == 'NeedsLogin' ? 'Tailscale needs to sign in again' : 'Remote access is offline',
    [
      if (since != null) 'Offline since ${agoLabel(since, now)}.',
      'Away from home the app cannot reach the server.',
    ].join(' '),
    (c) => c.danger,
    Icons.cloud_off_outlined,
  );
}

IconData _osIcon(String? os) => switch (os) {
      'android' => Icons.phone_android,
      'iOS' || 'ios' => Icons.phone_iphone,
      'windows' || 'linux' || 'macOS' || 'macos' => Icons.computer,
      _ => Icons.devices_other,
    };

String _osName(String? os) => switch (os) {
      'android' => 'Android',
      'iOS' || 'ios' => 'iOS',
      'windows' => 'Windows',
      'linux' => 'Linux',
      'macOS' || 'macos' => 'macOS',
      null || '' => '',
      _ => os,
    };

/// Server → Network: this server's Tailscale node, and the devices paired
/// with it (admins).
class NetworkView extends StatelessWidget {
  final ApiClient api;
  const NetworkView({super.key, required this.api});

  @override
  Widget build(BuildContext context) {
    return LiveBuilder<NetworkInfo>(
      load: api.getNetwork,
      interval: const Duration(seconds: 15),
      builder: (context, info, live) {
        if (!info.supported) return const ServerTooOld();
        if (!info.installed) {
          return ScriptsMissing(info.outdated
              ? 'The scripts on the server are older than this page. Run the installer again.'
              : 'The server address and its devices need a small script on the server.');
        }
        return _Network(info, live, admin: api.userRole == 'admin');
      },
    );
  }
}

class _Network extends StatelessWidget {
  final NetworkInfo info;
  final LiveState live;
  final bool admin;
  const _Network(this.info, this.live, {required this.admin});

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final status = remoteStatus(info, now);
    final stale = info.stale || live.error != null;
    final server = info.server;
    final off = server == null;

    final main = <Widget>[
      _StatusCard(status),
      for (final warning in server?.health ?? const <String>[]) NoticeBanner(warning),
      if (info.state == 'not running')
        EmptyState(
          icon: Icons.public_off_outlined,
          title: 'Turn on remote access',
          message: 'Run this on the server to reach it away from home. '
              'The steps are in docs/runbooks/anywhere-access.md.',
          extra: const CommandBox(enableCommand),
        )
      else if (server != null) ...[
        const SectionLabel('This server'),
        _ServerCard(info, server, now),
      ],
    ];
    final devices = <Widget>[
      if (!off) ..._deviceSection(context),
    ];

    return PageList(children: [
      PageHeader(
        title: 'Network',
        subtitle: live.error != null
            ? 'Connection lost · last update ${agoLabel(live.updatedAt, now)}'
            : stale && info.updatedAt != null
                ? 'Last update ${agoLabel(info.updatedAt!, now)}'
                : 'Live',
        actions: [
          if (stale) StatusPill(label: 'Stale', color: context.colors.warning),
          IconButton.outlined(
            onPressed: live.refresh,
            tooltip: 'Refresh',
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      LayoutBuilder(builder: (context, box) {
        if (box.maxWidth < 760 || devices.isEmpty) {
          return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch, children: [...main, ...devices]);
        }
        return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: main)),
          const SizedBox(width: 20),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: devices)),
        ]);
      }),
    ]);
  }

  List<Widget> _deviceSection(BuildContext context) {
    final list = info.devices;
    final label = info.deviceCount == 0
        ? 'Paired devices'
        : 'Paired devices · ${info.devicesOnline} of ${info.deviceCount} online';
    if (list == null) {
      // Members see how many, not whose.
      return [
        SectionLabel(label),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Text(
              info.deviceCount == 0
                  ? 'No device is paired for use away from home.'
                  : '${info.deviceCount} ${info.deviceCount == 1 ? 'device is' : 'devices are'} paired. '
                      'Only an admin can see which.',
            ),
          ),
        ),
      ];
    }
    return [
      SectionLabel(label),
      if (list.isEmpty)
        const Card(
          child: Padding(
            padding: EdgeInsets.all(18),
            child: Text('No device is paired yet. Add one under Settings → Devices.'),
          ),
        )
      else
        GroupCard(children: [for (final d in list) _DeviceRow(d)]),
    ];
  }
}

class _StatusCard extends StatelessWidget {
  final RemoteStatus status;
  const _StatusCard(this.status);

  @override
  Widget build(BuildContext context) {
    final color = status.color(context.colors);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IconBadge(status.icon, color: color),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(status.headline,
                      style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16)),
                  const SizedBox(height: 4),
                  Text(status.detail, style: context.caption),
                ],
              ),
            ),
            const SizedBox(width: 10),
            StatusPill(label: status.label, color: color),
          ],
        ),
      ),
    );
  }
}

class _ServerCard extends StatelessWidget {
  final NetworkInfo info;
  final TailnetServer s;
  final DateTime now;
  const _ServerCard(this.info, this.s, this.now);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final expiry = s.keyExpiry;
    final days = expiry?.difference(now).inDays;
    final host = s.dnsName ?? info.tailnetUrl?.replaceFirst('https://', '');
    final rows = <_Row>[
      if (s.ips.isNotEmpty) _Row('Tailscale IP', s.ips.join('\n'), copy: s.ips.first),
      if (host != null) _Row('Name', host, copy: host),
      if (info.lanUrl != null) _Row('Home address', info.lanUrl!, copy: info.lanUrl),
      _Row(
        'Status',
        s.online == false ? 'Offline' : 'Connected to Tailscale',
        color: s.online == false ? colors.danger : colors.success,
      ),
      if (s.version != null) _Row('Version', s.version!),
      if (s.os != null) _Row('System', _osName(s.os)),
      if (s.tailnet != null) _Row('Tailnet', s.tailnet!),
      _Row(
        'Key',
        expiry == null
            ? 'Does not expire'
            : days! < 0
                ? 'Expired ${formatDate(expiry)}'
                : 'Expires ${formatDate(expiry)} · in $days ${days == 1 ? 'day' : 'days'}',
        color: expiry == null
            ? null
            : days! < 0
                ? colors.danger
                : days <= 30
                    ? colors.warning
                    : null,
      ),
      if (s.https != null)
        _Row('HTTPS', s.https! ? 'On' : 'Off · the app needs HTTPS certificates',
            color: s.https! ? null : colors.warning),
      if (s.magicDns != null)
        _Row('MagicDNS', s.magicDns! ? 'On' : 'Off', color: s.magicDns! ? null : colors.warning),
    ];
    return Card(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        child: Column(children: rows),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  final String label;
  final String value;
  final String? copy;
  final Color? color;
  const _Row(this.label, this.value, {this.copy, this.color});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 104, child: Text(label, style: context.caption)),
          Expanded(
            child: SelectableText(value,
                style: TextStyle(
                    color: color,
                    fontFamily: copy == null ? null : 'monospace',
                    fontFeatures: const [FontFeature.tabularFigures()])),
          ),
          if (copy != null)
            SizedBox(
              height: 24,
              width: 32,
              child: IconButton(
                padding: EdgeInsets.zero,
                iconSize: 17,
                tooltip: 'Copy',
                icon: const Icon(Icons.copy),
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: copy!));
                  if (context.mounted) showSnack(context, 'Copied');
                },
              ),
            ),
        ],
      ),
    );
  }
}

class _DeviceRow extends StatelessWidget {
  final TailnetDevice d;
  const _DeviceRow(this.d);

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final now = DateTime.now();
    final path = switch (d.connection) {
      'direct' => 'Direct',
      'relay' => 'Via relay',
      'idle' => 'Idle',
      _ => d.lastSeen == null ? 'Not seen yet' : 'Last seen ${agoLabel(d.lastSeen!, now)}',
    };
    return ListTile(
      leading: IconBadge(_osIcon(d.os), color: d.online ? colors.success : colors.muted),
      title: Text(d.name),
      subtitle: Text([
        if (d.ips.isNotEmpty) d.ips.first,
        if (_osName(d.os).isNotEmpty) _osName(d.os),
        path,
      ].join(' · ')),
      trailing: StatusPill(
        label: d.online ? 'Online' : 'Offline',
        color: d.online ? colors.success : colors.muted,
      ),
    );
  }
}
