import 'dart:convert';

import 'package:http/http.dart' as http;

/// Telegram Bot API surface HomeOps needs (§3: outbound long-poll, no webhook).
abstract class TelegramBot {
  /// Sends a message; returns the Telegram message id (as string).
  Future<String> sendMessage(int chatId, String text);

  /// Long-polls updates after [offset]; returns messages sent to the bot.
  Future<List<TelegramUpdate>> pollUpdates(int offset, {int timeoutSeconds = 25});
}

class TelegramUpdate {
  final int updateId;
  final int chatId;
  final String text;
  const TelegramUpdate(this.updateId, this.chatId, this.text);
}

class HttpTelegramBot implements TelegramBot {
  final String token;
  final http.Client _client;
  final Uri _base;

  HttpTelegramBot(this.token, {http.Client? client, Uri? base})
      : _client = client ?? http.Client(),
        _base = base ?? Uri.parse('https://api.telegram.org/bot');

  Uri _url(String method) => _base.replace(path: '${_base.path}$token/$method');

  @override
  Future<String> sendMessage(int chatId, String text) async {
    final res = await _client.post(
      _url('sendMessage'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'chat_id': chatId, 'text': text}),
    );
    if (res.statusCode != 200) {
      throw StateError('telegram sendMessage -> ${res.statusCode}: ${res.body}');
    }
    final decoded = jsonDecode(res.body) as Map<String, Object?>;
    final result = decoded['result'] as Map<String, Object?>?;
    return '${result?['message_id'] ?? ''}';
  }

  @override
  Future<List<TelegramUpdate>> pollUpdates(int offset,
      {int timeoutSeconds = 25}) async {
    final res = await _client.get(_url('getUpdates').replace(queryParameters: {
      'offset': '$offset',
      'timeout': '$timeoutSeconds',
      'allowed_updates': '["message"]',
    }));
    if (res.statusCode != 200) {
      throw StateError('telegram getUpdates -> ${res.statusCode}: ${res.body}');
    }
    final decoded = jsonDecode(res.body) as Map<String, Object?>;
    final results = (decoded['result'] as List?) ?? const [];
    final out = <TelegramUpdate>[];
    for (final r in results) {
      final m = r as Map<String, Object?>;
      final msg = m['message'] as Map<String, Object?>?;
      final chat = msg?['chat'] as Map<String, Object?>?;
      final chatId = chat?['id'];
      final text = msg?['text'];
      // Stickers, photos etc. come through with empty text so the poll
      // offset still moves past them.
      out.add(TelegramUpdate((m['update_id'] as num).toInt(),
          chatId is int ? chatId : 0, text is String ? text : ''));
    }
    return out;
  }
}

/// In-memory fake for tests (task 1.8/2.5/3.4): records sends, queues updates,
/// and can be told to fail the next send.
class FakeTelegramBot implements TelegramBot {
  final List<({int chatId, String text})> sent = [];
  final List<TelegramUpdate> queued = [];
  int failuresRemaining = 0;

  @override
  Future<String> sendMessage(int chatId, String text) async {
    if (failuresRemaining > 0) {
      failuresRemaining--;
      throw StateError('fake telegram failure');
    }
    sent.add((chatId: chatId, text: text));
    return '${sent.length}';
  }

  @override
  Future<List<TelegramUpdate>> pollUpdates(int offset,
      {int timeoutSeconds = 25}) async {
    final ready = queued.where((u) => u.updateId >= offset).toList();
    queued.removeWhere((u) => u.updateId >= offset);
    return ready;
  }
}
