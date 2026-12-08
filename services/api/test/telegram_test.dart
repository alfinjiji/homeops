import 'dart:convert';

import 'package:homeops_api/src/telegram.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group('HttpTelegramBot', () {
    test('sendMessage posts chat_id/text and returns message_id', () async {
      late http.Request seen;
      final client = MockClient((req) async {
        seen = req;
        return http.Response(
            jsonEncode({'ok': true, 'result': {'message_id': 41}}), 200);
      });
      final bot = HttpTelegramBot('TOK', client: client);
      final id = await bot.sendMessage(123, 'hello');
      expect(id, '41');
      expect(seen.url.path, contains('TOKBOT/sendMessage'.replaceAll('BOT', '')) );
      final body = jsonDecode(seen.body) as Map<String, Object?>;
      expect(body['chat_id'], 123);
      expect(body['text'], 'hello');
    });

    test('pollUpdates parses message updates', () async {
      final client = MockClient((req) async {
        expect(req.url.queryParameters['offset'], '7');
        return http.Response(
            jsonEncode({
              'ok': true,
              'result': [
                {'update_id': 7, 'message': {'chat': {'id': 99}, 'text': '/link 123456'}},
                {'update_id': 8, 'message': {'chat': {'id': 99}, 'text': 'hi'}},
                {'update_id': 9, 'message': {'chat': {'id': 99}}}, // no text
              ]
            }),
            200);
      });
      final bot = HttpTelegramBot('TOK', client: client);
      final updates = await bot.pollUpdates(7);
      // Non-text updates are returned with empty text, so the poll offset
      // moves past them instead of re-fetching them forever.
      expect(updates.length, 3);
      expect(updates.last.updateId, 9);
      expect(updates.last.text, isEmpty);
      expect(updates.first.text, '/link 123456');
      expect(updates.first.chatId, 99);
    });

    test('non-200 raises StateError', () async {
      final client = MockClient((_) async => http.Response('nope', 500));
      final bot = HttpTelegramBot('TOK', client: client);
      expect(() => bot.sendMessage(1, 'x'), throwsStateError);
    });
  });

  group('FakeTelegramBot', () {
    test('records sends, fails N times, queues updates by offset', () async {
      final fake = FakeTelegramBot()..failuresRemaining = 1;
      expect(() => fake.sendMessage(1, 'a'), throwsStateError);
      await fake.sendMessage(1, 'a');
      expect(fake.sent, hasLength(1));
      fake.queued.addAll([
        const TelegramUpdate(5, 1, '/start'),
        const TelegramUpdate(9, 1, 'later'),
      ]);
      final got = await fake.pollUpdates(6);
      expect(got.map((u) => u.updateId), [9]);
    });
  });
}
