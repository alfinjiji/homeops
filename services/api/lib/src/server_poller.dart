import 'config.dart';
import 'db.dart';
import 'docker_client.dart';
import 'helpers.dart';

/// Polls Docker (via socket-proxy) into server_hosts/server_services and
/// raises server reminders (task 2.5). Runs in-process on a 30s timer from
/// bin/server.dart; [pollOnce] is also the integration-test entry point.
class ServerPoller {
  final Db db;
  final DockerClient docker;
  final Config config;
  final ServerAlerter alerter;

  ServerPoller(this.db, this.docker, this.config, {ServerAlerter? alerter})
      : alerter = alerter ?? ServerAlerter();

  /// Services sharing a name across compose projects are stored as
  /// `project/service`, so one never overwrites (or is acted on as) another.
  List<ContainerInfo> _qualifyDuplicates(List<ContainerInfo> all) {
    final projects = <String, Set<String>>{};
    for (final c in all) {
      projects.putIfAbsent(c.serviceName, () => {}).add(c.composeProject);
    }
    return [
      for (final c in all)
        (projects[c.serviceName]!.length < 2 || c.composeProject.isEmpty)
            ? c
            : ContainerInfo(
                id: c.id,
                name: c.name,
                image: c.image,
                status: c.status,
                health: c.health,
                composeProject: c.composeProject,
                serviceName: '${c.composeProject}/${c.serviceName}',
                running: c.running,
              ),
    ];
  }

  Future<Map<String, Object?>> pollOnce({DateTime? nowOverride}) async {
    final now = (nowOverride ?? DateTime.now()).toUtc();
    try {
      final containers = _qualifyDuplicates(await docker.listContainers());
      final hostRow = await db.queryOne('''
        INSERT INTO server_hosts(name, hostname, agent_last_seen_at)
        VALUES (@n,@h,@now)
        ON CONFLICT (hostname) DO UPDATE
          SET agent_last_seen_at=@now, updated_at=now()
        RETURNING id
      ''', {'n': config.dockerHostName, 'h': config.dockerHostName, 'now': now});
      final hostId = hostRow!['id'].toString();

      final statsByService = <String, ContainerStats>{};
      for (final c in containers) {
        ContainerStats? st;
        if (c.running) {
          st = await docker.stats(c.name);
          if (st != null) statsByService[c.serviceName] = st;
        }
        await db.query('''
          INSERT INTO server_services(host_id, compose_project, service_name,
            container_name, image, status, health, cpu_percent, mem_bytes, snapshot_at)
          VALUES (@h,@p,@s,@cn,@img,@st,@health,@cpu,@mem,@now)
          ON CONFLICT (host_id, service_name) DO UPDATE SET
            compose_project=EXCLUDED.compose_project,
            container_name=EXCLUDED.container_name,
            image=EXCLUDED.image,
            status=EXCLUDED.status,
            health=EXCLUDED.health,
            cpu_percent=EXCLUDED.cpu_percent,
            mem_bytes=EXCLUDED.mem_bytes,
            snapshot_at=EXCLUDED.snapshot_at
        ''', {
          'h': hostId, 'p': c.composeProject, 's': c.serviceName,
          'cn': c.name, 'img': c.image, 'st': c.status, 'health': c.health,
          'cpu': st?.cpuPercent, 'mem': st?.memBytes, 'now': now,
        });
      }
      if (containers.isNotEmpty) {
        final names = containers.map((c) => c.serviceName).toList();
        await db.query('''
          DELETE FROM server_services WHERE host_id=@h AND service_name <> ALL(@names)
        ''', {'h': hostId, 'names': names});
      }

      final alerts = await alerter.evaluate(
        db,
        hostId: hostId,
        hostName: config.dockerHostName,
        containers: containers,
        statsByService: statsByService,
        diskBytes: await docker.diskUsageBytes(),
        diskAlertBytes: config.dockerDiskAlertBytes,
        now: now,
      );
      return {'ok': true, 'services': containers.length, 'alerts_created': alerts};
    } catch (e) {
      return {'ok': false, 'error': '$e'};
    }
  }
}

/// Stateful alert evaluator: down/unhealthy immediatly, CPU>90% sustained
/// for 5 minutes, Docker disk usage over an absolute configured threshold.
/// Recovery completes the open alert reminders for that service.
class ServerAlerter {
  final _downSince = <String, DateTime>{};
  final _cpuSince = <String, DateTime>{};
  final _cpuAlerted = <String>{};

  Future<int> evaluate(
    Db db, {
    required String hostId,
    required String hostName,
    required List<ContainerInfo> containers,
    required Map<String, ContainerStats> statsByService,
    required int diskBytes,
    required int diskAlertBytes,
    required DateTime now,
  }) async {
    final hh = await db.queryOne(
        'SELECT id FROM households ORDER BY created_at LIMIT 1');
    if (hh == null) return 0;
    final hid = hh['id'].toString();
    var created = 0;

    Future<bool> insertReminder(String title, String body, String dedupe) async {
      final rows = await db.query('''
        INSERT INTO reminders(household_id, kind, title, body, scheduled_for, dedupe_key)
        VALUES (@h,'server',@t,@b,@now,@dk)
        ON CONFLICT (dedupe_key) DO NOTHING
        RETURNING id
      ''', {'h': hid, 't': title, 'b': body, 'now': now, 'dk': dedupe});
      return rows.isNotEmpty;
    }

    final seenKeys = <String>{};
    for (final c in containers) {
      final key = '$hostId:${c.serviceName}';
      seenKeys.add(key);
      final down = !c.running ||
          c.status == 'exited' ||
          c.status == 'dead' ||
          c.health == 'unhealthy';
      if (down) {
        final since = _downSince.putIfAbsent(key, () => now);
        final dedupe =
            'serverdown:$hostName:${c.serviceName}:${since.toIso8601String()}';
        if (await insertReminder(
          '${c.serviceName} is ${c.health == 'unhealthy' && c.running ? 'unhealthy' : 'down'}',
          '$hostName · ${c.composeProject} · container ${c.name} (${c.status})',
          dedupe,
        )) {
          created++;
        }
      } else {
        if (_downSince.remove(key) != null) {
          await db.query('''
            UPDATE reminders SET status='done', completed_at=@now
            WHERE kind='server' AND status='pending'
              AND dedupe_key LIKE @pat
          ''', {
            'now': now,
            'pat': 'serverdown:$hostName:${c.serviceName}:%',
          });
        }
      }

      // Sustained CPU
      final st = statsByService[c.serviceName];
      if (st != null && st.cpuPercent > 90) {
        final since = _cpuSince.putIfAbsent(key, () => now);
        if (now.difference(since) >= const Duration(minutes: 5) &&
            !_cpuAlerted.contains(key)) {
          final dedupe =
              'servercpu:$hostName:${c.serviceName}:${since.toIso8601String()}';
          if (await insertReminder(
            '${c.serviceName} CPU above 90%',
            '$hostName · ${st.cpuPercent.toStringAsFixed(0)}% sustained for 5 minutes',
            dedupe,
          )) {
            created++;
          }
          _cpuAlerted.add(key);
        }
      } else {
        _cpuSince.remove(key);
        _cpuAlerted.remove(key);
      }
    }
    // Forget state for vanished services.
    _downSince.removeWhere((k, _) => !seenKeys.contains(k));
    _cpuSince.removeWhere((k, _) => !seenKeys.contains(k));
    _cpuAlerted.removeWhere((k) => !seenKeys.contains(k));

    // Docker disk usage (absolute threshold; Docker API has no host %).
    if (diskAlertBytes > 0 && diskBytes > diskAlertBytes) {
      final day = isoDate(DateTime.utc(now.year, now.month, now.day));
      if (await insertReminder(
        'Docker disk usage is high',
        '$hostName · ${(diskBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB used by Docker (threshold ${(diskAlertBytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB)',
        'serverdisk:$hostName:$day',
      )) {
        created++;
      }
    }
    return created;
  }
}
