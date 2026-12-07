import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';

class _ServerData {
  final List<ServerHost> hosts;
  final List<ServerService> services;
  const _ServerData(this.hosts, this.services);
}

class ServerScreen extends StatefulWidget {
  final ApiClient api;
  const ServerScreen({super.key, required this.api});

  @override
  State<ServerScreen> createState() => _ServerScreenState();
}

class _ServerScreenState extends State<ServerScreen> {
  late Future<_ServerData> _future;
  String? _busyService;

  bool get _isAdmin => widget.api.userRole == 'admin';

  @override
  void initState() {
    super.initState();
    _load();
  }

  void _load() {
    _future = () async {
      final results = await Future.wait<dynamic>([
        widget.api.getServerHosts(),
        widget.api.getServerServices(),
      ]);
      return _ServerData(
        results[0] as List<ServerHost>,
        results[1] as List<ServerService>,
      );
    }();
  }

  void _reload() => setState(_load);

  @override
  Widget build(BuildContext context) {
    return AsyncBody<_ServerData>(
        future: _future,
        isEmpty: (d) => d.services.isEmpty,
        empty: const EmptyState(
          icon: Icons.dns_outlined,
          title: 'No server snapshots yet',
          message:
              'The API polls Docker every 30 seconds via docker-socket-proxy. If this stays empty, check DOCKER_API_URL and the proxy service.',
        ),
        onRetry: _reload,
        builder: (context, data) {
          final anyStale = data.services.any((s) => s.stale) ||
              data.hosts.any((h) => h.stale);
          final byHost = <String, List<ServerService>>{};
          for (final s in data.services) {
            byHost.putIfAbsent(s.hostName, () => []).add(s);
          }
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text('Home server',
                        style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600)),
                  ),
                  TextButton.icon(
                    onPressed: _reload,
                    icon: const Icon(Icons.refresh),
                    label: const Text('Refresh'),
                  ),
                ],
              ),
              const SizedBox(height: 2),
              Text(
                _isAdmin
                    ? 'Docker services on your host. Start/stop/restart is admin-only and audited.'
                    : 'Docker services on your host (read-only for members).',
                style: const TextStyle(color: kText3, fontSize: 13),
              ),
              if (anyStale) ...[
                const SizedBox(height: 12),
                const Card(
                  child: ListTile(
                    leading: Icon(Icons.warning_amber_outlined, color: kWarn),
                    title: Text('Snapshot is stale'),
                    subtitle: Text(
                        'The poller has not reported recently — docker-socket-proxy or the API may be down. Showing the last known state.'),
                  ),
                ),
              ],
              for (final entry in byHost.entries) ...[
                SectionLabel(entry.key),
                Card(
                  child: Column(
                    children: [
                      for (var i = 0; i < entry.value.length; i++) ...[
                        if (i > 0) const Divider(height: 1),
                        _tile(entry.value[i]),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          );
        },
    );
  }

  Widget _tile(ServerService s) {
    final busy = _busyService == s.serviceName;
    final statusColor = s.isDown
        ? kDanger
        : s.health == 'healthy'
            ? kSuccess
            : kText2;
    final statusLabel = s.health == 'unhealthy'
        ? 'Unhealthy'
        : s.isRunning
            ? 'Running'
            : s.status;
    final memLabel = s.memBytes == null
        ? null
        : '${(s.memBytes! / (1024 * 1024)).toStringAsFixed(0)} MB';
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(s.serviceName,
                    style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 15)),
              ),
              StatusPill(label: statusLabel, color: statusColor),
              if (s.stale) ...[
                const SizedBox(width: 6),
                const StatusPill(label: 'Stale', color: kWarn),
              ],
            ],
          ),
          const SizedBox(height: 2),
          Text(
            [
              if (s.composeProject.isNotEmpty) s.composeProject,
              if (s.image != null) s.image!,
              if (s.cpuPercent != null) '${s.cpuPercent!.toStringAsFixed(0)}% CPU',
              if (memLabel != null) memLabel,
              if (s.snapshotAt != null) 'snapshot ${formatDate(s.snapshotAt)}',
            ].join(' · '),
            style: const TextStyle(color: kText3, fontSize: 13),
          ),
          if (_isAdmin)
            Row(
              children: [
                if (s.isRunning) ...[
                  TextButton(
                    onPressed: busy ? null : () => _confirm(s, 'restart'),
                    child: const Text('Restart'),
                  ),
                  TextButton(
                    onPressed: busy ? null : () => _confirm(s, 'stop'),
                    child: const Text('Stop'),
                  ),
                ] else
                  TextButton(
                    onPressed: busy ? null : () => _confirm(s, 'start'),
                    child: const Text('Start'),
                  ),
                if (busy) ...[
                  const SizedBox(width: 8),
                  const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2)),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Future<void> _confirm(ServerService s, String action) async {
    bool ok;
    if (action == 'start') {
      ok = await showDialog<bool>(
            context: context,
            builder: (_) => AlertDialog(
              title: Text('Start ${s.serviceName}?'),
              content: const Text('This starts the container on your home server.'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel')),
                FilledButton(
                    onPressed: () => Navigator.pop(context, true),
                    child: const Text('Start')),
              ],
            ),
          ) ??
          false;
    } else {
      final ctrl = TextEditingController();
      ok = await showDialog<bool>(
            context: context,
            builder: (_) => AlertDialog(
              title: Text('${action == 'stop' ? 'Stop' : 'Restart'} ${s.serviceName}?'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Type the service name to confirm.'),
                  const SizedBox(height: 12),
                  TextField(
                    controller: ctrl,
                    decoration: InputDecoration(hintText: s.serviceName),
                    autofocus: true,
                  ),
                ],
              ),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(context, false),
                    child: const Text('Cancel')),
                FilledButton(
                  onPressed: () =>
                      Navigator.pop(context, ctrl.text.trim() == s.serviceName),
                  child: Text(action == 'stop' ? 'Stop' : 'Restart'),
                ),
              ],
            ),
          ) ??
          false;
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Service name didn’t match — cancelled.')));
        return;
      }
    }
    if (!ok || !mounted) return;
    setState(() => _busyService = s.serviceName);
    try {
      await widget.api.serverAction(s.serviceName, action);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('${s.serviceName}: $action requested')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Action failed: $e')));
    } finally {
      if (mounted) {
        setState(() => _busyService = null);
        _reload();
      }
    }
  }
}
