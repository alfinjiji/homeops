import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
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
}
