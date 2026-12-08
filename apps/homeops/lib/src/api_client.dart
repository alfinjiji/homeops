import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'cache_store.dart';
import 'models.dart';

abstract class TokenStore {
  Future<String?> readAccess();
  Future<String?> readRefresh();
  Future<void> write(String access, String refresh);
  Future<void> clear();
}

class SecureTokenStore implements TokenStore {
  final FlutterSecureStorage _s;
  SecureTokenStore([FlutterSecureStorage? storage])
    : _s = storage ?? const FlutterSecureStorage();
  @override
  Future<String?> readAccess() => _s.read(key: 'access_token');
  @override
  Future<String?> readRefresh() => _s.read(key: 'refresh_token');
  @override
  Future<void> write(String access, String refresh) async {
    await _s.write(key: 'access_token', value: access);
    await _s.write(key: 'refresh_token', value: refresh);
  }

  @override
  Future<void> clear() async {
    await _s.delete(key: 'access_token');
    await _s.delete(key: 'refresh_token');
  }
}

class MemoryTokenStore implements TokenStore {
  String? access;
  String? refresh;
  @override
  Future<String?> readAccess() async => access;
  @override
  Future<String?> readRefresh() async => refresh;
  @override
  Future<void> write(String a, String r) async {
    access = a;
    refresh = r;
  }

  @override
  Future<void> clear() async {
    access = null;
    refresh = null;
  }
}

class ApiException implements Exception {
  final int status;
  final String code;
  final String message;
  const ApiException(this.status, this.code, this.message);
  @override
  String toString() => 'ApiException($status $code: $message)';
}

class ApiNetworkException implements Exception {
  final String message;
  const ApiNetworkException(this.message);
  @override
  String toString() => 'Network: $message';
}

/// Thrown when a stock adjustment was queued offline instead of applied.
class QueuedOfflineException implements Exception {
  final String clientOpId;
  const QueuedOfflineException(this.clientOpId);
}

class AdjustResult {
  final bool queued;
  final String clientOpId;
  final Map<String, dynamic>? response;
  const AdjustResult.applied(this.response, this.clientOpId) : queued = false;
  const AdjustResult.queued(this.clientOpId) : queued = true, response = null;
}

class ApiClient {
  String baseUrl;
  final TokenStore tokens;
  final OfflineCache? cache;
  final http.Client _http;
  final ValueNotifier<bool> offline = ValueNotifier(false);

  /// Set when the server rejects the stored session (password changed,
  /// account deactivated, token expired); the app returns to login.
  final ValueNotifier<bool> sessionExpired = ValueNotifier(false);
  Future<bool>? _refreshing;
  static const _timeout = Duration(seconds: 20);
  static const _uploadTimeout = Duration(seconds: 90);
  String? householdId;
  String? userEmail;
  String? userRole;

  ApiClient({
    required this.baseUrl,
    TokenStore? tokenStore,
    this.cache,
    http.Client? httpClient,
  }) : tokens = tokenStore ?? SecureTokenStore(),
       _http = httpClient ?? http.Client();

  bool get hasSession {
    // Synchronous hint is impossible with async storage; callers use
    // restoreSession(). This getter is for tests with MemoryTokenStore.
    return tokens is MemoryTokenStore &&
        (tokens as MemoryTokenStore).refresh != null;
  }

  Future<bool> restoreSession() async {
    final refresh = await tokens.readRefresh();
    if (refresh == null) return false;
    // We may be offline: treat a stored refresh token as a session and let
    // the first API call refresh/401-flow sort out validity.
    return true;
  }

  /// Cached data and queued changes belong to one account on one server.
  Future<void> _claimCache(String owner) async {
    final c = cache;
    if (c == null) return;
    final saved = (await c.read('cache_owner'))?.data;
    // No recorded owner means a cache from before this check (kept, so
    // changes queued before upgrading are not lost).
    if (saved != null && saved != owner) await c.clearUserData();
    if (saved != owner) await c.save('cache_owner', owner);
  }

  Future<void> _storeAuth(Map<String, dynamic> j) async {
    final userId = (j['user'] as Map?)?['id']?.toString();
    if (userId != null) await _claimCache('$baseUrl|$userId');
    sessionExpired.value = false;
    await tokens.write(
      j['access_token'].toString(),
      j['refresh_token'].toString(),
    );
    final memberships = j['memberships'] as List?;
    if (memberships != null && memberships.isNotEmpty) {
      final first = (memberships.first as Map).cast<String, dynamic>();
      householdId = first['id']?.toString();
      userRole = first['role']?.toString();
    }
    final user = j['user'] as Map?;
    userEmail = user?['email']?.toString();
  }

  Future<Map<String, dynamic>> login(String email, String password) async {
    final j = await _request(
      'POST',
      '/auth/login',
      body: {'email': email, 'password': password},
      auth: false,
    );
    await _storeAuth(j);
    userEmail = email;
    return j;
  }

  Future<Map<String, dynamic>> acceptInvite(
    String code,
    String displayName,
    String password,
  ) async {
    final j = await _request(
      'POST',
      '/invites/accept',
      body: {'code': code, 'display_name': displayName, 'password': password},
      auth: false,
    );
    await _storeAuth(j);
    return j;
  }

  Future<void> logout() async {
    try {
      final refresh = await tokens.readRefresh();
      if (refresh != null) {
        await _request(
          'POST',
          '/auth/logout',
          body: {'refresh_token': refresh},
          auth: false,
          retry: false,
        );
      }
    } catch (_) {
      // best-effort; local tokens are cleared regardless
    }
    await tokens.clear();
    await cache?.clearUserData();
    householdId = null;
    userEmail = null;
    userRole = null;
  }

  /// Refresh tokens are single-use, so concurrent callers must share one
  /// refresh: a second use of the same token revokes the whole session.
  Future<bool> _refreshTokens() =>
      _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);

  Future<bool> _doRefresh() async {
    final refresh = await tokens.readRefresh();
    if (refresh == null) return false;
    try {
      final res = await _http
          .post(
            Uri.parse('$baseUrl/auth/refresh'),
            headers: {'content-type': 'application/json'},
            body: jsonEncode({'refresh_token': refresh}),
          )
          .timeout(_timeout);
      if (res.statusCode != 200) {
        // Only a rejection ends the session; a 502 while the server
        // restarts must not sign the user out.
        if (res.statusCode == 401) {
          await tokens.clear();
          sessionExpired.value = true;
        }
        return false;
      }
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      await _storeAuth(j);
      offline.value = false;
      return true;
    } catch (_) {
      return false;
    }
  }

  Uri _uri(String path, bool withHousehold) {
    var uri = Uri.parse('$baseUrl$path');
    if (withHousehold &&
        householdId != null &&
        !uri.queryParameters.containsKey('household_id')) {
      uri = uri.replace(
        queryParameters: {...uri.queryParameters, 'household_id': householdId!},
      );
    }
    return uri;
  }

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
    bool auth = true,
    bool retry = true,
  }) async {
    final withHousehold = method == 'GET' || method == 'DELETE';
    var uri = _uri(path, withHousehold);
    final payload = <String, Object?>{...?body};
    if ((method == 'POST' || method == 'PATCH') &&
        householdId != null &&
        payload.isNotEmpty &&
        !payload.containsKey('household_id') &&
        !path.startsWith('/auth') &&
        !path.startsWith('/invites')) {
      payload['household_id'] = householdId;
    }
    final headers = <String, String>{'content-type': 'application/json'};
    if (auth) {
      final access = await tokens.readAccess();
      if (access != null) headers['authorization'] = 'Bearer $access';
    }
    http.Response res;
    final limit = payload.containsKey('content_base64')
        ? _uploadTimeout
        : _timeout;
    try {
      final encoded = payload.isEmpty ? null : jsonEncode(payload);
      final sending = switch (method) {
        'GET' => _http.get(uri, headers: headers),
        'DELETE' => _http.delete(uri, headers: headers),
        'POST' => _http.post(uri, headers: headers, body: encoded),
        'PATCH' => _http.patch(uri, headers: headers, body: encoded),
        _ => throw ArgumentError(method),
      };
      res = await sending.timeout(limit);
    } on ApiException {
      rethrow;
    } catch (e) {
      offline.value = true;
      throw ApiNetworkException(e.toString());
    }
    if (res.statusCode == 401 && auth && retry) {
      if (await _refreshTokens()) {
        return _request(method, path, body: body, auth: auth, retry: false);
      }
    }
    offline.value = false;
    Object? decoded;
    if (res.body.isNotEmpty) {
      try {
        decoded = jsonDecode(res.body);
      } catch (_) {
        decoded = null;
      }
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      final m = decoded is Map
          ? decoded.cast<String, dynamic>()
          : <String, dynamic>{};
      throw ApiException(
        res.statusCode,
        m['code']?.toString() ?? 'error',
        m['message']?.toString() ?? 'request failed (${res.statusCode})',
      );
    }
    if (decoded is Map) return decoded.cast<String, dynamic>();
    return {'value': decoded};
  }

  /// Follows `next_cursor` so long lists are not silently cut off.
  Future<Map<String, dynamic>> _requestAll(String path) async {
    final items = <dynamic>[];
    String? cursor;
    for (var page = 0; page < 20; page++) {
      final j = await _request(
        'GET',
        cursor == null ? path : '$path&cursor=$cursor',
      );
      items.addAll(j['items'] as List? ?? const []);
      cursor = j['next_cursor']?.toString();
      if (cursor == null) break;
    }
    return {'items': items};
  }

  // ---- cache-first GET helpers ----

  Future<T> _cached<T>(
    String key,
    T Function(Map<String, dynamic>) parse,
    Future<Map<String, dynamic>> Function() fetchRaw,
  ) async {
    try {
      final raw = await fetchRaw();
      await cache?.save(key, raw);
      return parse(raw);
    } on ApiNetworkException {
      final cached = await cache?.read(key);
      if (cached != null && cached.data is Map) {
        return parse((cached.data as Map).cast<String, dynamic>());
      }
      rethrow;
    }
  }

  Future<Dashboard> getDashboard() => _cached(
    'dashboard',
    Dashboard.fromJson,
    () => _request('GET', '/dashboard'),
  );

  Future<List<Bill>> getBills() async {
    final raw = await _cached<Map<String, dynamic>>(
      'bills',
      (j) => j,
      () => _requestAll('/bills?limit=100'),
    );
    return (raw['items'] as List? ?? const [])
        .map((e) => Bill.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<Bill> getBill(String id) =>
      _cached('bill_$id', Bill.fromJson, () => _request('GET', '/bills/$id'));

  Future<Bill> createBill(Map<String, Object?> body) async {
    final j = await _request('POST', '/bills', body: body);
    return Bill.fromJson(j);
  }

  Future<Bill> patchBill(String id, Map<String, Object?> body) async {
    final j = await _request('PATCH', '/bills/$id', body: body);
    return Bill.fromJson(j);
  }

  Future<void> archiveBill(String id) async {
    await _request('DELETE', '/bills/$id');
  }

  Future<Occurrence> payOccurrence(
    String billId,
    String occId,
    Map<String, Object?> body,
  ) async {
    final j = await _request(
      'POST',
      '/bills/$billId/occurrences/$occId/pay',
      body: body,
    );
    return Occurrence.fromJson(j);
  }

  Future<List<GroceryItem>> getGrocery({
    String? location,
    String query = '',
  }) async {
    final qp = <String, String>{'limit': '100'};
    if (location != null && location != 'all') qp['location'] = location;
    if (query.isNotEmpty) qp['q'] = query;
    final qs = qp.entries
        .map((e) => '${e.key}=${Uri.encodeQueryComponent(e.value)}')
        .join('&');
    Map<String, dynamic> parseRaw(Map<String, dynamic> j) => j;
    // Send queued offline changes first so the list reflects them.
    try {
      await flushQueue();
    } catch (_) {}
    try {
      final raw = await _requestAll('/grocery-items?$qs');
      if (location == null && query.isEmpty) {
        await cache?.save('grocery', raw);
      }
      final parsed = parseRaw(raw);
      return (parsed['items'] as List? ?? const [])
          .map((e) => GroceryItem.fromJson((e as Map).cast<String, dynamic>()))
          .toList();
    } on ApiNetworkException {
      final cached = await cache?.read('grocery');
      if (cached?.data is Map) {
        final raw = (cached!.data as Map).cast<String, dynamic>();
        var items = (raw['items'] as List? ?? const [])
            .map(
              (e) => GroceryItem.fromJson((e as Map).cast<String, dynamic>()),
            )
            .toList();
        if (location != null && location != 'all') {
          items = items.where((i) => i.location == location).toList();
        }
        if (query.isNotEmpty) {
          items = items
              .where((i) => i.name.toLowerCase().contains(query.toLowerCase()))
              .toList();
        }
        return items;
      }
      rethrow;
    }
  }

  Future<GroceryItem> createGrocery(Map<String, Object?> body) async {
    final j = await _request('POST', '/grocery-items', body: body);
    return GroceryItem.fromJson(j);
  }

  Future<GroceryItem> patchGrocery(String id, Map<String, Object?> body) async {
    final j = await _request('PATCH', '/grocery-items/$id', body: body);
    return GroceryItem.fromJson(j);
  }

  Future<List<Map<String, dynamic>>> getMovements(String itemId) async {
    final j = await _request(
      'GET',
      '/grocery-items/$itemId/movements?limit=100',
    );
    return (j['items'] as List? ?? const [])
        .map((e) => (e as Map).cast<String, dynamic>())
        .toList();
  }

  Future<AdjustResult> adjustStock(
    String itemId,
    double delta,
    String kind, {
    String? note,
    String? clientOpId,
    String? batchId,
    DateTime? expiryDate,
  }) async {
    final opId = clientOpId ?? OfflineCache.newOpId();
    final body = <String, Object?>{
      'delta': delta,
      'kind': kind,
      if (note != null) 'note': note,
      'client_op_id': opId,
      if (batchId != null) 'batch_id': batchId,
      if (expiryDate != null)
        'expiry_date':
            '${expiryDate.year}-${expiryDate.month.toString().padLeft(2, '0')}-${expiryDate.day.toString().padLeft(2, '0')}',
    };
    try {
      final j = await _request(
        'POST',
        '/grocery-items/$itemId/adjust',
        body: body,
      );
      return AdjustResult.applied(j, opId);
    } on ApiNetworkException {
      final c = cache;
      if (c != null) {
        await c.enqueue({
          'client_op_id': opId,
          'item_id': itemId,
          'delta': delta,
          'kind': kind,
          if (note != null) 'note': note,
          if (batchId != null) 'batch_id': batchId,
          if (expiryDate != null) 'expiry_date': body['expiry_date'],
        });
        return AdjustResult.queued(opId);
      }
      rethrow;
    }
  }

  Future<int>? _flushing;

  Future<int> flushQueue() =>
      _flushing ??= _flushQueue().whenComplete(() => _flushing = null);

  Future<int> _flushQueue() async {
    final c = cache;
    if (c == null) return 0;
    var applied = 0;
    final ops = await c.loadQueue();
    for (final op in ops) {
      try {
        await _request(
          'POST',
          '/grocery-items/${op['item_id']}/adjust',
          body: {
            'delta': op['delta'],
            'kind': op['kind'],
            'note': op['note'],
            'client_op_id': op['client_op_id'],
            if (op['batch_id'] != null) 'batch_id': op['batch_id'],
            if (op['expiry_date'] != null) 'expiry_date': op['expiry_date'],
          },
        );
        await c.removeOp(op['client_op_id'].toString());
        applied++;
      } on ApiNetworkException {
        break; // still offline; retry next successful read
      } on ApiException catch (e) {
        // Drop only changes the server will never accept (item deleted,
        // invalid quantity). Server errors and expired sessions keep them.
        if (!const {400, 404, 409, 422}.contains(e.status)) break;
        await c.removeOp(op['client_op_id'].toString());
      }
    }
    return applied;
  }

  Future<List<ShoppingList>> getShoppingLists() async {
    final raw = await _cached<Map<String, dynamic>>(
      'shopping',
      (j) => j,
      () => _request('GET', '/shopping-lists'),
    );
    return (raw['items'] as List? ?? const [])
        .map((e) => ShoppingList.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<ShoppingList> createShoppingList(String name) async {
    final j = await _request('POST', '/shopping-lists', body: {'name': name});
    return ShoppingList.fromJson(j);
  }

  Future<void> addShoppingItem(String listId, Map<String, Object?> body) async {
    await _request('POST', '/shopping-lists/$listId/items', body: body);
  }

  Future<void> completeShoppingList(String listId) async {
    await _request('POST', '/shopping-lists/$listId/complete', body: {});
  }

  Future<ShoppingList> createListFromLowStock() async {
    final j = await _request(
      'POST',
      '/shopping-lists/from-low-stock',
      body: {},
    );
    return ShoppingList.fromJson(j);
  }

  Future<void> patchShoppingItem(
    String listId,
    String itemId,
    Map<String, Object?> body,
  ) async {
    await _request(
      'PATCH',
      '/shopping-lists/$listId/items/$itemId',
      body: body,
    );
  }

  Future<void> restockShoppingItem(
    String listId,
    String itemId,
    double quantity,
  ) async {
    await _request(
      'POST',
      '/shopping-lists/$listId/items/$itemId/restock',
      body: {'quantity': quantity},
    );
  }

  Future<List<Note>> getNotes({String search = ''}) async {
    List<Note> parse(Map<String, dynamic> raw) =>
        (raw['items'] as List? ?? const [])
            .map((e) => Note.fromJson((e as Map).cast<String, dynamic>()))
            .toList();
    if (search.isEmpty) {
      return parse(
        await _cached<Map<String, dynamic>>(
          'notes',
          (j) => j,
          () => _requestAll('/notes?limit=100'),
        ),
      );
    }
    // Searches never overwrite the cached full list; offline they filter it.
    try {
      return parse(
        await _requestAll(
          '/notes?limit=100&search=${Uri.encodeQueryComponent(search)}',
        ),
      );
    } on ApiNetworkException {
      final cached = await cache?.read('notes');
      if (cached?.data is! Map) rethrow;
      final q = search.toLowerCase();
      return parse((cached!.data as Map).cast<String, dynamic>())
          .where(
            (n) =>
                n.title.toLowerCase().contains(q) ||
                n.body.toLowerCase().contains(q),
          )
          .toList();
    }
  }

  Future<Note> createNote(Map<String, Object?> body) async {
    final j = await _request('POST', '/notes', body: body);
    return Note.fromJson(j);
  }

  Future<void> archiveNote(String id) async {
    await _request('DELETE', '/notes/$id');
  }

  Future<Note> patchNote(String id, Map<String, Object?> body) async {
    final j = await _request('PATCH', '/notes/$id', body: body);
    return Note.fromJson(j);
  }

  Future<List<Reminder>> getReminders() async {
    final raw = await _cached<Map<String, dynamic>>(
      'reminders',
      (j) => j,
      () => _requestAll('/reminders?status=pending&limit=100'),
    );
    return (raw['items'] as List? ?? const [])
        .map((e) => Reminder.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<Reminder> createReminder(Map<String, Object?> body) async {
    final j = await _request('POST', '/reminders', body: body);
    return Reminder.fromJson(j);
  }

  Future<void> completeReminder(String id) async {
    await _request('POST', '/reminders/$id/complete', body: {});
  }

  Future<void> snoozeReminder(String id, {int days = 1}) async {
    await _request('POST', '/reminders/$id/snooze', body: {'days': days});
  }

  Future<Household> getHousehold() async {
    final j = await _cached<Map<String, dynamic>>(
      'household',
      (x) => x,
      () => _request('GET', '/household'),
    );
    return Household.fromJson(j);
  }

  Future<List<Member>> getMembers() async {
    final j = await _request('GET', '/household/members');
    return (j['items'] as List? ?? const [])
        .map((e) => Member.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<Member> patchMember(String userId, Map<String, Object?> body) async {
    final j = await _request('PATCH', '/household/members/$userId', body: body);
    return Member.fromJson(j);
  }

  Future<ProfileData> getProfile() async {
    final j = await _request('GET', '/auth/me');
    final profile = ProfileData.fromJson(j);
    userEmail = profile.email;
    userRole = profile.primaryRole;
    householdId ??= profile.memberships.isEmpty
        ? householdId
        : profile.memberships.first.householdId;
    return profile;
  }

  Future<ProfileData> updateDisplayName(String name) async {
    final j = await _request('PATCH', '/auth/me', body: {'display_name': name});
    return ProfileData.fromJson(j);
  }

  /// Server revokes all sessions on credential change; callers should clear
  /// local tokens and return to the login screen afterwards.
  Future<void> changePassword(String current, String newPassword) async {
    await _request(
      'POST',
      '/auth/change-password',
      body: {'current_password': current, 'new_password': newPassword},
    );
  }

  Future<void> changeEmail(String currentPassword, String newEmail) async {
    await _request(
      'POST',
      '/auth/change-email',
      body: {'current_password': currentPassword, 'new_email': newEmail},
    );
  }

  Future<void> archiveGrocery(String id) async {
    await _request('DELETE', '/grocery-items/$id');
  }

  Future<Map<String, dynamic>> createInvite(String email, String role) =>
      _request('POST', '/invites', body: {'email': email, 'role': role});

  Future<List<ServerHost>> getServerHosts() async {
    final j = await _request('GET', '/server/hosts');
    return (j['items'] as List? ?? const [])
        .map((e) => ServerHost.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<List<ServerService>> getServerServices() async {
    final j = await _request('GET', '/server/services');
    return (j['items'] as List? ?? const [])
        .map((e) => ServerService.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<Map<String, dynamic>> serverAction(String service, String action) =>
      _request(
        'POST',
        '/server/services/$service/$action',
        body: {'confirm': true},
      );

  Future<List<TrendPoint>> getBillTrends({
    String? billId,
    int months = 12,
  }) async {
    final qs = StringBuffer('/bills/trends?months=$months');
    if (billId != null) qs.write('&bill_id=$billId');
    final j = await _request('GET', qs.toString());
    return (j['months'] as List? ?? const [])
        .map((e) => TrendPoint.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<List<ReceiptFile>> getReceipts(String billId, String occId) async {
    final j = await _request(
      'GET',
      '/bills/$billId/occurrences/$occId/receipts',
    );
    return (j['items'] as List? ?? const [])
        .map((e) => ReceiptFile.fromJson((e as Map).cast<String, dynamic>()))
        .toList();
  }

  Future<ReceiptFile> uploadReceipt(
    String billId,
    String occId, {
    required String filename,
    required String contentType,
    required List<int> bytes,
  }) async {
    final j = await _request(
      'POST',
      '/bills/$billId/occurrences/$occId/receipts',
      body: {
        'filename': filename,
        'content_type': contentType,
        'content_base64': base64Encode(bytes),
      },
    );
    return ReceiptFile.fromJson(j);
  }

  Future<List<int>> downloadReceipt(
    String receiptId, {
    bool retry = true,
  }) async {
    final access = await tokens.readAccess();
    final http.Response res;
    try {
      res = await _http
          .get(
            Uri.parse('$baseUrl/receipts/$receiptId/content'),
            headers: {if (access != null) 'authorization': 'Bearer $access'},
          )
          .timeout(_uploadTimeout);
    } catch (e) {
      throw ApiNetworkException(e.toString());
    }
    if (res.statusCode == 401 && retry && await _refreshTokens()) {
      return downloadReceipt(receiptId, retry: false);
    }
    if (res.statusCode < 200 || res.statusCode >= 300) {
      throw ApiException(
        res.statusCode,
        'error',
        'download failed (${res.statusCode})',
      );
    }
    return res.bodyBytes;
  }

  Future<void> deleteReceipt(String receiptId) async {
    await _request('DELETE', '/receipts/$receiptId');
  }

  Future<Map<String, dynamic>> telegramLinkCode() =>
      _request('POST', '/settings/telegram/link-code', body: {});
}
