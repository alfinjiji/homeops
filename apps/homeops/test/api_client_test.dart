import 'dart:convert';
import 'dart:io';

import 'package:homeops/src/api_client.dart';
import 'package:homeops/src/cache_store.dart';
import 'package:homeops/src/local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('ApiClient auth refresh flow', () {
    test('401 triggers one refresh and retries the original request', () async {
      var refreshCalls = 0;
      var dashboardCalls = 0;
      final tokens = MemoryTokenStore()
        ..access = 'old-access'
        ..refresh = 'old-refresh';
      final client = MockClient((req) async {
        if (req.url.path == '/auth/refresh') {
          refreshCalls++;
          return http.Response(
              jsonEncode({
                'access_token': 'new-access',
                'refresh_token': 'new-refresh',
                'memberships': [
                  {'id': 'hh1', 'role': 'admin'}
                ],
                'user': {'id': 'u1', 'email': 'a@b.c', 'display_name': 'A'},
              }),
              200);
        }
        if (req.url.path == '/dashboard') {
          dashboardCalls++;
          if (req.headers['authorization'] != 'Bearer new-access') {
            return http.Response(jsonEncode({'code': 'unauthorized', 'message': 'expired'}), 401);
          }
          return http.Response(
              jsonEncode({
                'counts': {'overdue_bills': 1, 'open_reminders': 3},
                'upcoming_bills': [],
                'recent_payments': [],
                'today': '2026-12-06',
              }),
              200);
        }
        return http.Response('{}', 404);
      });
      final api = ApiClient(
          baseUrl: 'http://test', tokenStore: tokens, httpClient: client);
      api.householdId = 'hh1';
      final dash = await api.getDashboard();
      expect(dash.count('overdue_bills'), 1);
      expect(refreshCalls, 1);
      expect(dashboardCalls, 2); // initial 401 + retry
      expect(tokens.access, 'new-access');
    });
  });

  group('offline stock queue', () {
    test('queues on network failure and flushes exactly once', () async {
      final dir = await Directory.systemTemp.createTemp('homeops_cache_test');
      addTearDown(() => dir.delete(recursive: true));
      final cache = OfflineCache(overrideDir: dir);
      var online = false;
      var adjustCalls = 0;
      final client = MockClient((req) async {
        if (!online) throw http.ClientException('no route');
        if (req.url.path.contains('/adjust')) {
          adjustCalls++;
          return http.Response(
              jsonEncode({'item': {}, 'movement': {'id': 'm1'}}), 200);
        }
        return http.Response('{}', 404);
      });
      final api = ApiClient(
        baseUrl: 'http://test',
        tokenStore: MemoryTokenStore(),
        cache: cache,
        httpClient: client,
      );
      final result = await api.adjustStock('item1', -1, 'consume');
      expect(result.queued, isTrue);
      expect((await cache.loadQueue()).length, 1);

      online = true;
      final flushed = await api.flushQueue();
      expect(flushed, 1);
      expect(adjustCalls, 1);
      expect((await cache.loadQueue()), isEmpty);
      // Second flush is a no-op: the op cannot be applied twice.
      expect(await api.flushQueue(), 0);
      expect(adjustCalls, 1);
    });
  });

  group('LocalNotifications id stability', () {
    test('plugin instance can be constructed without a platform', () {
      // Construction must not touch platform channels (init is lazy).
      expect(LocalNotifications(), isNotNull);
    });
  });
}
