import 'package:material_ui/material_ui.dart';

import '../src/api_client.dart';
import '../src/format.dart';
import '../src/models.dart';
import '../src/theme.dart';
import '../src/widgets.dart';
import 'health_view.dart';
import 'storage_view.dart';
import 'usage_view.dart';

class _ServerData {
  final List<ServerHost> hosts;
  final List<ServerService> services;
  const _ServerData(this.hosts, this.services);
}

class ServicesView extends StatefulWidget {
  final ApiClient api;
  const ServicesView({super.key, required this.api});

  @override
  State<ServicesView> createState() => _ServicesViewState();
}

class _ServicesViewState extends State<ServicesView> {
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
        message: 'The API polls Docker every 30 seconds via docker-socket-proxy. If this stays empty, check DOCKER_API_URL and the proxy service.',
      ),
      onRetry: _reload,
      builder: (context, data) {
        final anyStale =
            data.services.any((s) => s.stale) || data.hosts.any((h) => h.stale);
        final byHost = <String, List<ServerService>>{};
        for (final s in data.services) {
          byHost.putIfAbsent(s.hostName, () => []).add(s);
        }
        final down = data.services.where((s) => s.isDown).length;
        return PageList(
          children: [
            PageHeader(
              title: 'Services',
              subtitle: _isAdmin
                  ? 'Docker services on your host. Actions are admin-only and audited.'
                  : 'Docker services on your host (read-only for members).',
              actions: [
                IconButton.outlined(
                  onPressed: _reload,
                  tooltip: 'Refresh',
                  icon: const Icon(Icons.refresh),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Align(
              alignment: Alignment.centerLeft,
              child: StatusPill(
                label: down > 0
                    ? '$down of ${data.services.length} need attention'
                    : data.services.length == 1
                    ? '1 service healthy'
                    : 'All ${data.services.length} services healthy',
                color: down == 0
                    ? context.colors.success
                    : context.colors.danger,
              ),
            ),
            if (anyStale) ...[
              const SizedBox(height: 12),
              Card(
                child: ListTile(
                  leading: IconBadge(
                    Icons.warning_amber_outlined,
                    color: context.colors.warning,
                  ),
                  title: const Text('Snapshot is stale'),
                  subtitle: const Text(
                    'The poller has not reported recently — docker-socket-proxy or the API may be down. Showing the last known state.',
                  ),
                ),
              ),
            ],
            for (final entry in byHost.entries) ...[
              SectionLabel(entry.key),
              GroupCard(children: entry.value.map(_tile).toList()),
            ],
          ],
        );
      },
    );
  }

  Widget _tile(ServerService s) {
    final colors = context.colors;
    final busy = _busyService == s.serviceName;
    final statusColor = s.isDown
        ? colors.danger
        : s.health == 'healthy'
        ? colors.success
        : colors.info;
    final statusLabel = s.health == 'unhealthy'
        ? 'Unhealthy'
        : s.isRunning
        ? 'Running'
        : s.status.isEmpty
        ? 'Unknown'
        : s.status[0].toUpperCase() + s.status.substring(1);
    final memLabel = s.memBytes == null
        ? null
        : '${(s.memBytes! / (1024 * 1024)).toStringAsFixed(0)} MB';
    final danger = TextButton.styleFrom(
      foregroundColor: Theme.of(context).colorScheme.error,
    );
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          IconBadge(Icons.dns_outlined, color: statusColor),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        s.serviceName,
                        style: const TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 15,
                        ),
                      ),
                    ),
                    StatusPill(label: statusLabel, color: statusColor),
                    if (s.stale) ...[
                      const SizedBox(width: 6),
                      StatusPill(label: 'Stale', color: colors.warning),
                    ],
                  ],
                ),
                const SizedBox(height: 2),
                Text(
                  [
                    if (s.composeProject.isNotEmpty) s.composeProject,
                    if (s.image != null) s.image!,
                    if (s.cpuPercent != null)
                      '${s.cpuPercent!.toStringAsFixed(0)}% CPU',
                    if (memLabel != null) memLabel,
                    if (s.snapshotAt != null)
                      'snapshot ${formatDate(s.snapshotAt)}',
                  ].join(' · '),
                  style: context.caption,
                ),
                if (_isAdmin) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (s.isRunning) ...[
                        OutlinedButton.icon(
                          onPressed: busy ? null : () => _confirm(s, 'restart'),
                          icon: const Icon(Icons.restart_alt, size: 18),
                          label: const Text('Restart'),
                        ),
                        TextButton.icon(
                          style: danger,
                          onPressed: busy ? null : () => _confirm(s, 'stop'),
                          icon: const Icon(
                            Icons.stop_circle_outlined,
                            size: 18,
                          ),
                          label: const Text('Stop'),
                        ),
                      ] else
                        FilledButton.icon(
                          onPressed: busy ? null : () => _confirm(s, 'start'),
                          icon: const Icon(Icons.play_arrow, size: 18),
                          label: const Text('Start'),
                        ),
                      if (busy) const BusyIndicator(),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirm(ServerService s, String action) async {
    final bool ok;
    if (action == 'start') {
      ok = await confirmDialog(
        context,
        title: 'Start ${s.serviceName}?',
        message: 'This starts the container on your home server.',
        actionLabel: 'Start',
      );
    } else {
      // Stop/restart require typing the service name; the action stays
      // disabled until it matches.
      final verb = action == 'stop' ? 'Stop' : 'Restart';
      var typed = '';
      ok =
          await showDialog<bool>(
            context: context,
            builder: (_) => StatefulBuilder(
              builder: (context, setLocal) {
                final matches = typed.trim() == s.serviceName;
                return AlertDialog(
                  title: Text('$verb ${s.serviceName}?'),
                  content: DialogBody(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('Type “${s.serviceName}” to confirm.'),
                        const SizedBox(height: 12),
                        TextField(
                          autofocus: true,
                          decoration: const InputDecoration(
                            labelText: 'Service name',
                          ),
                          onChanged: (v) => setLocal(() => typed = v),
                          onSubmitted: (v) {
                            if (v.trim() == s.serviceName) {
                              Navigator.pop(context, true);
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context, false),
                      child: const Text('Cancel'),
                    ),
                    FilledButton(
                      style: matches ? dangerButtonStyle(context) : null,
                      onPressed: matches
                          ? () => Navigator.pop(context, true)
                          : null,
                      child: Text(verb),
                    ),
                  ],
                );
              },
            ),
          ) ??
          false;
    }
    if (!ok || !mounted) return;
    setState(() => _busyService = s.serviceName);
    try {
      await widget.api.serverAction(s.id, action);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${s.serviceName}: $action requested')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Action failed. ${friendlyError(e)}')),
      );
    } finally {
      if (mounted) {
        setState(() => _busyService = null);
        _reload();
      }
    }
  }
}

/// Home server: live health, month-wise usage, and the Docker services.
class ServerScreen extends StatelessWidget {
  final ApiClient api;
  const ServerScreen({super.key, required this.api});

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 4,
      child: Column(
        children: [
          const TabBar(
            tabs: [
              Tab(text: 'Health'),
              Tab(text: 'Usage'),
              Tab(text: 'Services'),
              Tab(text: 'Storage'),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                HealthView(api: api),
                UsageView(api: api),
                ServicesView(api: api),
                StorageView(api: api),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
