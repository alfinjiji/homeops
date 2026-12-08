import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/src/cache_store.dart';
import 'package:homeops/src/update_check.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  group('compareVersions', () {
    test('orders numeric dotted versions', () {
      expect(compareVersions('0.1.0', '0.1.0'), 0);
      expect(compareVersions('0.1.1', '0.1.0'), greaterThan(0));
      expect(compareVersions('0.1.0', '0.1.1'), lessThan(0));
      expect(compareVersions('0.2.0', '0.1.9'), greaterThan(0));
      expect(compareVersions('1.0.0', '0.9.9'), greaterThan(0));
      expect(compareVersions('0.1', '0.1.0'), 0);
      expect(compareVersions('v0.2.0', '0.1.0'), greaterThan(0));
      expect(compareVersions('0.1.0+5', '0.1.0+1'), 0);
    });
  });

  group('UpdateChecker.checkLatest', () {
    UpdateChecker withBody(String body, int status) => UpdateChecker(
          client: MockClient((_) async => http.Response(body, status)),
        );

    test('returns info when latest is newer', () async {
      final checker = withBody(
          jsonEncode({
            'tag_name': 'v0.2.0',
            'html_url': 'https://example.com/releases/v0.2.0',
          }),
          200);
      final info = await checker.checkLatest('0.1.0');
      expect(info, isNotNull);
      expect(info!.latestVersion, '0.2.0');
      expect(info.tag, 'v0.2.0');
      expect(info.htmlUrl, contains('v0.2.0'));
    });

    test('returns null when current is latest or ahead', () async {
      final same = withBody(
          jsonEncode({'tag_name': 'v0.1.0', 'html_url': 'https://x'}), 200);
      expect(await same.checkLatest('0.1.0'), isNull);
      final older = withBody(
          jsonEncode({'tag_name': 'v0.0.9', 'html_url': 'https://x'}), 200);
      expect(await older.checkLatest('0.1.0'), isNull);
    });

    test('returns null on HTTP errors and malformed bodies', () async {
      expect(await withBody('rate limited', 403).checkLatest('0.1.0'), isNull);
      expect(await withBody('not json', 200).checkLatest('0.1.0'), isNull);
      expect(await withBody('{}', 200).checkLatest('0.1.0'), isNull);
    });

    test('returns null on network failure', () async {
      final checker = UpdateChecker(
          client: MockClient((_) async => throw http.ClientException('down')));
      expect(await checker.checkLatest('0.1.0'), isNull);
    });
  });

  group('checkForUpdateThrottled caching', () {
    const newerInfo = UpdateInfo(
      latestVersion: '0.2.0',
      tag: 'v0.2.0',
      htmlUrl: 'https://example.com/releases/v0.2.0',
    );

    Future<OfflineCache> seededCache(
        DateTime fetchedAt, Object? infoJson) async {
      final tmp = await Directory.systemTemp.createTemp('update_check_cache');
      addTearDown(() => tmp.delete(recursive: true));
      final cacheDir = Directory('${tmp.path}/homeops_cache');
      await cacheDir.create(recursive: true);
      await File('${cacheDir.path}/update_check.json').writeAsString(jsonEncode({
        'fetched_at': fetchedAt.toUtc().toIso8601String(),
        'data': {'info': infoJson},
      }));
      return OfflineCache(overrideDir: tmp);
    }

    Future<int> recentNullHonoured() async {
      final cache = await seededCache(DateTime.now().toUtc(), null);
      final checker = _CountingChecker(newerInfo);
      final result = await checkForUpdateThrottled('0.1.0',
          cache: cache, checker: checker);
      expect(result, isNull);
      return checker.calls;
    }

    test('recent negative verdict is reused without a network call', () async {
      expect(await recentNullHonoured(), 0);
    });

    test('negative verdict older than 30 min is rechecked (the 12h-cache bug)', () async {
      final twoHoursAgo =
          DateTime.now().toUtc().subtract(const Duration(hours: 2));
      final cache = await seededCache(twoHoursAgo, null);
      final checker = _CountingChecker(newerInfo);
      final result = await checkForUpdateThrottled('0.1.0',
          cache: cache, checker: checker);
      expect(result?.latestVersion, '0.2.0');
      expect(checker.calls, 1);
    });

    test('positive verdict within 12h is reused', () async {
      final oneHourAgo =
          DateTime.now().toUtc().subtract(const Duration(hours: 1));
      final cache = await seededCache(oneHourAgo, newerInfo.toJson());
      final checker = _CountingChecker(newerInfo);
      final result = await checkForUpdateThrottled('0.1.0',
          cache: cache, checker: checker);
      expect(result?.latestVersion, '0.2.0');
      expect(checker.calls, 0);
    });

    test('cached positive not newer than current version is rechecked', () async {
      final cache = await seededCache(DateTime.now().toUtc(), newerInfo.toJson());
      final checker = _CountingChecker(newerInfo);
      final result = await checkForUpdateThrottled('0.2.0',
          cache: cache, checker: checker);
      expect(checker.calls, 1);
      expect(result?.latestVersion, '0.2.0');
    });

    test('force bypasses a recent negative verdict', () async {
      final cache = await seededCache(DateTime.now().toUtc(), null);
      final checker = _CountingChecker(newerInfo);
      final result = await checkForUpdateThrottled('0.1.0',
          cache: cache, checker: checker, force: true);
      expect(result?.latestVersion, '0.2.0');
      expect(checker.calls, 1);
    });
  });
}

class _CountingChecker extends UpdateChecker {
  final UpdateInfo? result;
  int calls = 0;
  _CountingChecker(this.result);
  @override
  Future<UpdateInfo?> checkLatest(String currentVersion) async {
    calls++;
    return result;
  }
}
