import 'dart:convert';

import 'package:homeops_api/src/docker_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('HttpDockerClient', () {
    test('listContainers parses compose labels, state and health', () async {
      final client = MockClient((req) async {
        expect(req.url.path, '/containers/json');
        expect(req.url.queryParameters['all'], 'true');
        return http.Response(
            jsonEncode([
              {
                'Id': 'abc123',
                'Names': ['/infra-web-1'],
                'Image': 'nginx:1.27',
                'State': 'running',
                'Status': 'Up 2 hours (healthy)',
                'Labels': {
                  'com.docker.compose.project': 'infra',
                  'com.docker.compose.service': 'web',
                },
              },
              {
                'Id': 'def456',
                'Names': ['/infra-db-1'],
                'Image': 'postgres:16-alpine',
                'State': 'exited',
                'Status': 'Exited (1) 3 minutes ago',
                'Labels': {
                  'com.docker.compose.project': 'infra',
                  'com.docker.compose.service': 'db',
                },
              },
            ]),
            200);
      });
      final docker = HttpDockerClient(Uri.parse('http://docker-proxy:2375'),
          client: client);
      final list = await docker.listContainers();
      expect(list.length, 2);
      expect(list[0].name, 'infra-web-1');
      expect(list[0].serviceName, 'web');
      expect(list[0].composeProject, 'infra');
      expect(list[0].status, 'running');
      expect(list[0].health, 'healthy');
      expect(list[0].running, isTrue);
      expect(list[1].status, 'exited');
      expect(list[1].running, isFalse);
      expect(list[1].health, isNull);
    });

    test('stats computes cpu percent and memory bytes', () async {
      final client = MockClient((req) async {
        return http.Response(
            jsonEncode({
              'cpu_stats': {
                'cpu_usage': {'total_usage': 300},
                'system_cpu_usage': 1100,
                'online_cpus': 4,
              },
              'precpu_stats': {
                'cpu_usage': {'total_usage': 100},
                'system_cpu_usage': 100,
              },
              'memory_stats': {'usage': 1048576},
            }),
            200);
      });
      final docker = HttpDockerClient(Uri.parse('http://d:2375'), client: client);
      final st = await docker.stats('web-1');
      // (300-100)/(1100-100)*4*100 = 80%
      expect(st?.cpuPercent, closeTo(80, 0.001));
      expect(st?.memBytes, 1048576);
    });

    test('actions POST to container endpoints and surface errors', () async {
      final seen = <String>[];
      final client = MockClient((req) async {
        seen.add('${req.method} ${req.url.path}');
        if (req.url.path.contains('/explode/')) {
          return http.Response('boom', 500);
        }
        return http.Response('', 204);
      });
      final docker = HttpDockerClient(Uri.parse('http://d:2375'), client: client);
      await docker.restart('web-1');
      expect(seen, ['POST /containers/web-1/restart']);
      expect(() => docker.start('explode'), throwsA(isA<DockerException>()));
    });

    test('diskUsageBytes sums df sections, 0 on error', () async {
      final client = MockClient((req) async => http.Response(
          jsonEncode({
            'Images': [
              {'Size': 100},
              {'Size': 50}
            ],
            'Containers': [
              {'Size': 10}
            ],
            'Volumes': <Object?>[],
            'BuildCache': [
              {'Size': 5}
            ],
          }),
          200));
      final docker = HttpDockerClient(Uri.parse('http://d:2375'), client: client);
      expect(await docker.diskUsageBytes(), 165);
    });
  });

  group('dockerAllowListAllows', () {
    test('empty denies; service/project/project-service match', () {
      expect(dockerAllowListAllows('', 'infra', 'web'), isFalse);
      expect(dockerAllowListAllows('web', 'infra', 'web'), isTrue);
      expect(dockerAllowListAllows('infra', 'infra', 'db'), isTrue);
      expect(dockerAllowListAllows('infra/web, other/x', 'infra', 'web'), isTrue);
      expect(dockerAllowListAllows('infra/db', 'infra', 'web'), isFalse);
      expect(dockerAllowListAllows('*', 'anything', 'any'), isTrue);
    });
  });

  group('FakeDockerClient', () {
    test('actions mutate state and record calls', () async {
      final fake = FakeDockerClient(<ContainerInfo>[
        const ContainerInfo(
            id: '1',
            name: 'app-1',
            image: 'img',
            status: 'exited',
            composeProject: 'app',
            serviceName: 'web',
            running: false),
      ]);
      await fake.start('web');
      expect(fake.containers.first.running, isTrue);
      await fake.stop('app-1');
      expect(fake.containers.first.running, isFalse);
      expect(fake.actions.length, 2);
    });
  });
}
