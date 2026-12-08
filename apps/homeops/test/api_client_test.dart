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
                {'id': 'hh1', 'role': 'admin'},
              ],
              'user': {'id': 'u1', 'email': 'a@b.c', 'display_name': 'A'},
            }),
            200,
          );
        }
        if (req.url.path == '/dashboard') {
          dashboardCalls++;
          if (req.headers['authorization'] != 'Bearer new-access') {
            return http.Response(
              jsonEncode({'code': 'unauthorized', 'message': 'expired'}),
              401,
            );
          }
          return http.Response(
            jsonEncode({
              'counts': {'overdue_bills': 1, 'open_reminders': 3},
              'upcoming_bills': [],
              'recent_payments': [],
              'today': '2026-12-06',
            }),
            200,
          );
        }
        return http.Response('{}', 404);
      });
      final api = ApiClient(
        baseUrl: 'http://test',
        tokenStore: tokens,
        httpClient: client,
      );
      api.householdId = 'hh1';
      final dash = await api.getDashboard();
      expect(dash.count('overdue_bills'), 1);
      expect(refreshCalls, 1);
      expect(dashboardCalls, 2); // initial 401 + retry
      expect(tokens.access, 'new-access');
    });
  });

  group('session and cache safety', () {
    http.Response json(Object body, [int status = 200]) =>
        http.Response(jsonEncode(body), status);

    test('parallel 401s share one refresh and keep the session', () async {
      var refreshCalls = 0;
      final tokens = MemoryTokenStore()
        ..access = 'old'
        ..refresh = 'r1';
      final api = ApiClient(
        baseUrl: 'http://test',
        tokenStore: tokens,
        httpClient: MockClient((req) async {
          if (req.url.path == '/auth/refresh') {
            refreshCalls++;
            await Future<void>.delayed(const Duration(milliseconds: 10));
            return json({'access_token': 'new', 'refresh_token': 'r2'});
          }
          return req.headers['authorization'] == 'Bearer new'
              ? json({'items': []})
              : json({'code': 'unauthorized', 'message': 'x'}, 401);
        }),
      );
      await Future.wait([api.getBills(), api.getReminders(), api.getNotes()]);
      expect(refreshCalls, 1);
      expect(tokens.refresh, 'r2');
    });

    test('rejected refresh ends the session; a 502 does not', () async {
      Future<(ApiClient, MemoryTokenStore)> run(int refreshStatus) async {
        final tokens = MemoryTokenStore()
          ..access = 'old'
          ..refresh = 'r1';
        final api = ApiClient(
          baseUrl: 'http://test',
          tokenStore: tokens,
          httpClient: MockClient(
            (req) async => json({
              'code': 'x',
              'message': 'x',
            }, req.url.path == '/auth/refresh' ? refreshStatus : 401),
          ),
        );
        await expectLater(api.getBills(), throwsA(isA<ApiException>()));
        return (api, tokens);
      }

      final (dead, deadTokens) = await run(401);
      expect(dead.sessionExpired.value, isTrue);
      expect(deadTokens.refresh, isNull);
      final (alive, aliveTokens) = await run(502);
      expect(alive.sessionExpired.value, isFalse);
      expect(aliveTokens.refresh, 'r1');
    });

    test(
      'server errors keep queued changes; logout clears the cache',
      () async {
        final dir = await Directory.systemTemp.createTemp('homeops_queue_test');
        addTearDown(() => dir.delete(recursive: true));
        final cache = OfflineCache(overrideDir: dir);
        await cache.save('settings', {'api_base_url': 'http://test'});
        await cache.save('notes', {'items': []});
        await cache.enqueue({
          'client_op_id': 'a',
          'item_id': 'i',
          'delta': 1,
          'kind': 'restock',
        });
        var status = 500;
        final api = ApiClient(
          baseUrl: 'http://test',
          tokenStore: MemoryTokenStore(),
          cache: cache,
          httpClient: MockClient(
            (_) async => json({'code': 'x', 'message': 'x'}, status),
          ),
        );
        await api.flushQueue();
        expect(await cache.loadQueue(), hasLength(1));
        status = 404;
        await api.flushQueue();
        expect(await cache.loadQueue(), isEmpty);

        await api.logout();
        expect(await cache.read('notes'), isNull);
        expect(await cache.read('settings'), isNotNull);
      },
    );

    test('cache survives same account, clears for another', () async {
      final dir = await Directory.systemTemp.createTemp('homeops_owner_test');
      addTearDown(() => dir.delete(recursive: true));
      final cache = OfflineCache(overrideDir: dir);
      var userId = 'u1';
      final api = ApiClient(
        baseUrl: 'http://test',
        tokenStore: MemoryTokenStore(),
        cache: cache,
        httpClient: MockClient(
          (_) async => json({
            'access_token': 'a',
            'refresh_token': 'r',
            'user': {'id': userId},
          }),
        ),
      );
      await cache.enqueue({'client_op_id': 'before-upgrade'});
      await api.login('a@b.c', 'password1');
      await api.login('a@b.c', 'password1');
      expect(await cache.loadQueue(), hasLength(1));
      userId = 'u2';
      await api.login('d@e.f', 'password1');
      expect(await cache.loadQueue(), isEmpty);
    });

    test('lists follow next_cursor', () async {
      final api = ApiClient(
        baseUrl: 'http://test',
        tokenStore: MemoryTokenStore(),
        httpClient: MockClient((req) async {
          final second = req.url.queryParameters['cursor'] == 'p2';
          return json({
            'items': [
              {
                'id': second ? '2' : '1',
                'title': 't',
                'body': '',
                'author_id': 'u',
              },
            ],
            'next_cursor': second ? null : 'p2',
          });
        }),
      );
      expect((await api.getNotes()).map((n) => n.id), ['1', '2']);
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
            jsonEncode({
              'item': {},
              'movement': {'id': 'm1'},
            }),
            200,
          );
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
