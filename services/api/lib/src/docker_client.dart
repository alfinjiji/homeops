import 'dart:convert';

import 'package:http/http.dart' as http;

class DockerException implements Exception {
  final String message;
  const DockerException(this.message);
  @override
  String toString() => 'DockerException: $message';
}

class ContainerInfo {
  final String id;
  final String name;
  final String image;
  final String status; // running | exited | paused | created | restarting | dead | unknown
  final String? health; // healthy | unhealthy | starting | null
  final String composeProject;
  final String serviceName;
  final bool running;

  const ContainerInfo({
    required this.id,
    required this.name,
    required this.image,
    required this.status,
    this.health,
    required this.composeProject,
    required this.serviceName,
    required this.running,
  });

  ContainerInfo copyWith({String? status, bool? running, String? health}) =>
      ContainerInfo(
        id: id,
        name: name,
        image: image,
        status: status ?? this.status,
        health: health ?? this.health,
        composeProject: composeProject,
        serviceName: serviceName,
        running: running ?? this.running,
      );
}

class ContainerStats {
  final double cpuPercent;
  final int memBytes;
  const ContainerStats(this.cpuPercent, this.memBytes);
}

/// Docker Engine API surface HomeOps needs (via docker-socket-proxy, §3).
abstract class DockerClient {
  Future<List<ContainerInfo>> listContainers();
  Future<ContainerStats?> stats(String container);
  Future<void> start(String container);
  Future<void> stop(String container);
  Future<void> restart(String container);
  /// Total bytes used by Docker on the host (images+containers+volumes+build cache).
  /// 0 when unavailable. Docker has no host-filesystem-% endpoint, so disk
  /// alerting uses this absolute figure against a configured threshold.
  Future<int> diskUsageBytes();
}

class HttpDockerClient implements DockerClient {
  final Uri base;
  final http.Client _client;
  HttpDockerClient(Uri this.base, {http.Client? client})
      : _client = client ?? http.Client();

  Uri _u(String path) => base.replace(path: '${base.path}$path');

  Future<Map<String, dynamic>> _getJson(Uri uri) async {
    final res = await _client.get(uri);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DockerException('GET ${uri.path} -> ${res.statusCode}: ${res.body}');
    }
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  Future<List<dynamic>> _getList(Uri uri) async {
    final res = await _client.get(uri);
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw DockerException('GET ${uri.path} -> ${res.statusCode}: ${res.body}');
    }
    return jsonDecode(res.body) as List<dynamic>;
  }

  @override
  Future<List<ContainerInfo>> listContainers() async {
    final items = await _getList(_u('/containers/json').replace(
        queryParameters: {'all': 'true'}));
    final out = <ContainerInfo>[];
    for (final raw in items) {
      final m = raw as Map<String, dynamic>;
      final names = ((m['Names'] as List?) ?? const []).cast<Object?>();
      var name = m['Id']?.toString() ?? '';
      for (final n in names) {
        final s = n.toString();
        if (s.startsWith('/')) {
          name = s.substring(1);
          break;
        }
      }
      final labels = ((m['Labels'] as Map?) ?? const {}).cast<String, dynamic>();
      final project = labels['com.docker.compose.project']?.toString() ?? '';
      final service = labels['com.docker.compose.service']?.toString() ??
          (name.isEmpty ? (m['Id']?.toString() ?? 'unknown') : name);
      final state = (m['State']?.toString() ?? '').toLowerCase();
      final statusText = m['Status']?.toString() ?? '';
      String? health;
      if (statusText.contains('(healthy)')) {
        health = 'healthy';
      } else if (statusText.contains('(unhealthy)')) {
        health = 'unhealthy';
      } else if (statusText.contains('(health: starting)')) {
        health = 'starting';
      }
      final running = state == 'running';
      final status = switch (state) {
        'running' || 'paused' || 'created' || 'restarting' || 'removing' ||
        'dead' =>
          state,
        'exited' => 'exited',
        _ => statusText.toLowerCase().startsWith('up') ? 'running' : 'exited',
      };
      out.add(ContainerInfo(
        id: m['Id']?.toString() ?? name,
        name: name,
        image: m['Image']?.toString() ?? '',
        status: status,
        health: health,
        composeProject: project,
        serviceName: service,
        running: running,
      ));
    }
    return out;
  }

  @override
  Future<ContainerStats?> stats(String container) async {
    try {
      final j = await _getJson(
          _u('/containers/${Uri.encodeComponent(container)}/stats')
              .replace(queryParameters: {'stream': 'false'}));
      final cpu = j['cpu_stats'] as Map<String, dynamic>?;
      final pre = j['precpu_stats'] as Map<String, dynamic>?;
      double pct = 0;
      if (cpu != null) {
        final usage = cpu['cpu_usage'] as Map<String, dynamic>?;
        final total = (usage?['total_usage'] as num?)?.toDouble() ?? 0;
        final preUsage = pre?['cpu_usage'] as Map<String, dynamic>?;
        final preTotal = (preUsage?['total_usage'] as num?)?.toDouble() ?? 0;
        final sys = (cpu['system_cpu_usage'] as num?)?.toDouble() ?? 0;
        final preSys = (pre?['system_cpu_usage'] as num?)?.toDouble() ?? 0;
        final online = (cpu['online_cpus'] as num?)?.toInt() ?? 1;
        final cpuDelta = total - preTotal;
        final sysDelta = sys - preSys;
        if (sysDelta > 0) pct = (cpuDelta / sysDelta) * online * 100;
      }
      final mem = j['memory_stats'] as Map<String, dynamic>?;
      final memUsage = (mem?['usage'] as num?)?.toInt() ?? 0;
      return ContainerStats(pct, memUsage);
    } catch (_) {
      return null;
    }
  }

  Future<void> _postAction(String container, String action) async {
    final res = await _client.post(
        _u('/containers/${Uri.encodeComponent(container)}/$action'));
    if (res.statusCode != 204 && res.statusCode != 200 && res.statusCode != 304) {
      throw DockerException(
          'POST $action $container -> ${res.statusCode}: ${res.body}');
    }
  }

  @override
  Future<void> start(String container) => _postAction(container, 'start');
  @override
  Future<void> stop(String container) => _postAction(container, 'stop');
  @override
  Future<void> restart(String container) => _postAction(container, 'restart');

  @override
  Future<int> diskUsageBytes() async {
    try {
      final j = await _getJson(_u('/system/df'));
      var total = 0;
      for (final key in ['Images', 'Containers', 'Volumes', 'BuildCache']) {
        final list = j[key] as List?;
        if (list != null) {
          for (final e in list) {
            final m = e as Map<String, dynamic>;
            total += (m['Size'] as num?)?.toInt() ?? 0;
          }
        }
      }
      return total;
    } catch (_) {
      return 0;
    }
  }
}

/// In-memory fake for tests (task 2.5/2.6): mutable containers, records actions.
class FakeDockerClient implements DockerClient {
  List<ContainerInfo> containers;
  final List<({String action, String target})> actions = [];
  final Map<String, ContainerStats> statsByName = {};
  int diskBytes = 0;
  bool failList = false;

  FakeDockerClient(this.containers);

  void setStatus(String service, String status, {bool? running, String? health}) {
    containers = containers
        .map((c) => c.serviceName == service
            ? c.copyWith(status: status, running: running, health: health)
            : c)
        .toList();
  }

  @override
  Future<List<ContainerInfo>> listContainers() async {
    if (failList) throw const DockerException('fake docker unavailable');
    return containers;
  }

  @override
  Future<ContainerStats?> stats(String container) async =>
      statsByName[container];

  Future<void> _act(String action, String target) async {
    actions.add((action: action, target: target));
    containers = containers.map((c) {
      if (c.name == target || c.serviceName == target || c.id == target) {
        return c.copyWith(
          status: action == 'stop' ? 'exited' : 'running',
          running: action != 'stop',
        );
      }
      return c;
    }).toList();
  }

  @override
  Future<void> start(String container) => _act('start', container);
  @override
  Future<void> stop(String container) => _act('stop', container);
  @override
  Future<void> restart(String container) => _act('restart', container);

  @override
  Future<int> diskUsageBytes() async => diskBytes;
}

/// Allow-list matching: comma-separated entries; an entry matches when it
/// equals the service, the compose project, or `project/service`.
/// Empty allow-list denies everything (secure default).
bool dockerAllowListAllows(String allowList, String project, String service) {
  final entries = allowList
      .split(',')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();
  if (entries.isEmpty) return false;
  for (final e in entries) {
    if (e == '*' || e == service || e == project || e == '$project/$service') {
      return true;
    }
  }
  return false;
}
