import 'dart:io';

import 'package:postgres/postgres.dart' show ServerException;
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'bills.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'grocery.dart';
import 'helpers.dart';
import 'household.dart';
import 'docker_client.dart';
import 'notes_reminders.dart';
import 'server_handler.dart';

const String apiVersion = '0.1.0';

/// Shelf handler: auth, routing, problem-details error rendering (§5).
class HomeOpsApp {
  final Config config;
  final Db db;
  final AuthService auth;
  final BillsHandler bills;
  final GroceryHandler grocery;
  final NotesRemindersHandler notesReminders;
  final HouseholdHandler household;
  final DockerClient docker;
  final HomeServerHandler server;

  HomeOpsApp(this.config, this.db, {DockerClient? dockerClient})
      : auth = AuthService(db, config),
        bills = BillsHandler(db, config, AuthService(db, config)),
        grocery = GroceryHandler(db, AuthService(db, config)),
        notesReminders = NotesRemindersHandler(db, AuthService(db, config)),
        household = HouseholdHandler(db, AuthService(db, config)),
        docker = dockerClient ??
            HttpDockerClient(Uri.parse(config.dockerApiUrl)),
        server = HomeServerHandler(
            db, config, AuthService(db, config),
            dockerClient ??
                HttpDockerClient(Uri.parse(config.dockerApiUrl)));

  AuthService get _auth => bills.auth;

  Future<Response> call(Request req) async {
    try {
      final res = await _dispatch(req);
      return _cors(res);
    } on ApiException catch (e) {
      return _cors(problem(e));
    } on ServerException catch (e, st) {
      final mapped = _fromDatabase(e);
      if (mapped != null) return _cors(problem(mapped));
      stderr.writeln('database error: $e\n$st');
      return _cors(problem(ApiException.internal('internal error')));
    } catch (e, st) {
      stderr.writeln('unhandled: $e\n$st');
      return _cors(problem(ApiException.internal('internal error')));
    }
  }

  /// SQLSTATE class 22 (bad value, e.g. a non-uuid id) and class 23
  /// (constraint violation) come from request data.
  ApiException? _fromDatabase(ServerException e) {
    final code = e.code ?? '';
    if (code == '23505') return ApiException.conflict('already exists');
    if (code.startsWith('22') || code.startsWith('23')) {
      return ApiException.unprocessable('invalid value in request');
    }
    return null;
  }

  Response _cors(Response r) => r.change(headers: {
        'access-control-allow-origin': '*',
        'access-control-allow-headers': 'authorization,content-type',
        'access-control-allow-methods': 'GET,POST,PATCH,DELETE,OPTIONS',
      });

  Future<AuthUser> _requireAuth(Request req) async {
    final header = req.headers['authorization'] ?? '';
    if (!header.startsWith('Bearer ')) {
      throw ApiException.unauthorized('missing bearer token');
    }
    final user = await _auth.authenticate(header.substring(7).trim());
    if (user == null) throw ApiException.unauthorized('invalid or expired token');
    return user;
  }

  Future<Response> _dispatch(Request req) async {
    final seg = req.url.pathSegments;
    final m = req.method;

    if (m == 'OPTIONS') return Response(204);

    // ---- public ----
    if (seg.length == 1 && seg[0] == 'health' && m == 'GET') {
      try {
        await db.queryOne('SELECT 1 AS one');
        return jsonOk({'status': 'ok', 'db': 'up', 'version': apiVersion});
      } catch (e) {
        return jsonOk({'status': 'error', 'db': 'down', 'version': apiVersion},
            status: 503);
      }
    }

    if (seg.length == 2 && seg[0] == 'auth' && seg[1] == 'login' && m == 'POST') {
      final b = await readJsonBody(req);
      final ip = req.headers['x-forwarded-for'] ?? 'local';
      final res = await _auth.login(
        reqString(b, 'email'),
        reqString(b, 'password'),
        ip,
        device: optString(b, 'device_label'),
      );
      return jsonOk(res.toJson());
    }
    if (seg.length == 2 && seg[0] == 'auth' && seg[1] == 'refresh' && m == 'POST') {
      final b = await readJsonBody(req);
      final res = await _auth.refresh(reqString(b, 'refresh_token'));
      return jsonOk(res.toJson());
    }
    if (seg.length == 2 && seg[0] == 'auth' && seg[1] == 'logout' && m == 'POST') {
      final b = await readJsonBody(req);
      final tok = b['refresh_token'];
      if (tok is String) await _auth.logout(tok);
      return jsonOk({'ok': true});
    }
    if (seg.length == 2 && seg[0] == 'invites' && seg[1] == 'accept' && m == 'POST') {
      final b = await readJsonBody(req);
      final res = await _auth.acceptInvite(
        reqString(b, 'code'),
        reqString(b, 'display_name'),
        reqString(b, 'password'),
      );
      return jsonOk(res.toJson(), status: 201);
    }

    // ---- everything below requires auth ----
    final user = await _requireAuth(req);

    if (seg.isEmpty) return jsonOk({'app': 'homeops-api', 'version': apiVersion});

    switch (seg[0]) {
      case 'auth':
        if (seg.length == 2 && seg[1] == 'me' && m == 'GET') {
          return household.getProfile(req, user);
        }
        if (seg.length == 2 && seg[1] == 'me' && m == 'PATCH') {
          return household.updateProfile(req, user);
        }
        if (seg.length == 2 && seg[1] == 'change-password' && m == 'POST') {
          return household.changePassword(req, user);
        }
        if (seg.length == 2 && seg[1] == 'change-email' && m == 'POST') {
          return household.changeEmail(req, user);
        }
        break;
      case 'bills':
        if (seg.length == 2 && seg[1] == 'trends' && m == 'GET') {
          return bills.trends(req, user);
        }
        if (seg.length == 1 && m == 'GET') return bills.list(req, user);
        if (seg.length == 1 && m == 'POST') return bills.create(req, user);
        if (seg.length == 2) {
          if (m == 'GET') return bills.getOne(req, user, seg[1]);
          if (m == 'PATCH') return bills.patch(req, user, seg[1]);
          if (m == 'DELETE') return bills.archive(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'occurrences' && m == 'GET') {
          return bills.occurrences(req, user, seg[1]);
        }
        if (seg.length == 5 && seg[2] == 'occurrences' && seg[4] == 'pay' && m == 'POST') {
          return bills.pay(req, user, seg[1], seg[3]);
        }
        if (seg.length == 5 && seg[2] == 'occurrences' && seg[4] == 'receipts') {
          if (m == 'GET') return bills.listReceipts(req, user, seg[1], seg[3]);
          if (m == 'POST') return bills.uploadReceipt(req, user, seg[1], seg[3]);
        }
        break;
      case 'categories':
        if (seg.length == 1 && m == 'GET') return bills.categories(req, user);
        break;
      case 'grocery-items':
        if (seg.length == 1 && m == 'GET') return grocery.list(req, user);
        if (seg.length == 1 && m == 'POST') return grocery.create(req, user);
        if (seg.length == 2) {
          if (m == 'GET') return grocery.getOne(req, user, seg[1]);
          if (m == 'PATCH') return grocery.patch(req, user, seg[1]);
          if (m == 'DELETE') return grocery.archive(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'adjust' && m == 'POST') {
          return grocery.adjust(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'movements' && m == 'GET') {
          return grocery.movements(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'batches' && m == 'GET') {
          return grocery.batches(req, user, seg[1]);
        }
        break;
      case 'shopping-lists':
        if (seg.length == 2 && seg[1] == 'from-low-stock' && m == 'POST') {
          return grocery.fromLowStock(req, user);
        }
        if (seg.length == 1 && m == 'GET') return grocery.listLists(req, user);
        if (seg.length == 1 && m == 'POST') return grocery.createList(req, user);
        if (seg.length == 2 && m == 'GET') return grocery.getList(req, user, seg[1]);
        if (seg.length == 3 && seg[2] == 'complete' && m == 'POST') {
          return grocery.completeList(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'items' && m == 'POST') {
          return grocery.addItem(req, user, seg[1]);
        }
        if (seg.length == 4 && seg[2] == 'items' && m == 'PATCH') {
          return grocery.patchItem(req, user, seg[1], seg[3]);
        }
        if (seg.length == 5 && seg[2] == 'items' && seg[4] == 'restock' && m == 'POST') {
          return grocery.restockItem(req, user, seg[1], seg[3]);
        }
        break;
      case 'notes':
        if (seg.length == 1 && m == 'GET') return notesReminders.listNotes(req, user);
        if (seg.length == 1 && m == 'POST') return notesReminders.createNote(req, user);
        if (seg.length == 2) {
          if (m == 'GET') return notesReminders.getNote(req, user, seg[1]);
          if (m == 'PATCH') return notesReminders.patchNote(req, user, seg[1]);
          if (m == 'DELETE') return notesReminders.archiveNote(req, user, seg[1]);
        }
        break;
      case 'reminders':
        if (seg.length == 1 && m == 'GET') return notesReminders.listReminders(req, user);
        if (seg.length == 1 && m == 'POST') return notesReminders.createReminder(req, user);
        if (seg.length == 3 && seg[2] == 'complete' && m == 'POST') {
          return notesReminders.completeReminder(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'snooze' && m == 'POST') {
          return notesReminders.snoozeReminder(req, user, seg[1]);
        }
        break;
      case 'household':
        if (seg.length == 1 && m == 'GET') return household.getHousehold(req, user);
        if (seg.length == 1 && m == 'PATCH') return household.patchHousehold(req, user);
        if (seg.length == 2 && seg[1] == 'members' && m == 'GET') {
          return household.listMembers(req, user);
        }
        if (seg.length == 3 && seg[1] == 'members' && m == 'PATCH') {
          return household.patchMember(req, user, seg[2]);
        }
        break;
      case 'invites':
        if (seg.length == 1 && m == 'POST') return household.createInvite(req, user);
        break;
      case 'settings':
        if (seg.length == 3 && seg[1] == 'telegram' && seg[2] == 'link-code' && m == 'POST') {
          // body may be empty; drain it so keep-alive stays sane
          await readJsonBody(req).catchError((_) => <String, Object?>{});
          return household.telegramLinkCode(req, user);
        }
        break;
      case 'dashboard':
        if (seg.length == 1 && m == 'GET') return household.dashboard(req, user);
        break;
      case 'server':
        if (seg.length == 2 && seg[1] == 'hosts' && m == 'GET') {
          return server.hosts(req, user);
        }
        if (seg.length == 2 && seg[1] == 'services' && m == 'GET') {
          return server.services(req, user);
        }
        if (seg.length == 4 && seg[1] == 'services' && m == 'POST') {
          return server.action(req, user, seg[2], seg[3]);
        }
        break;
      case 'receipts':
        if (seg.length == 3 && seg[2] == 'content' && m == 'GET') {
          return bills.receiptContent(user, seg[1]);
        }
        if (seg.length == 2 && m == 'DELETE') {
          return bills.deleteReceipt(user, seg[1]);
        }
        break;
      case 'export':
        if (seg.length == 2 && seg[1] == 'bill-payments.csv' && m == 'GET') {
          return bills.exportCsv(req, user);
        }
        if (seg.length == 2 && seg[1] == 'grocery.csv' && m == 'GET') {
          return grocery.exportCsv(req, user);
        }
        break;
    }
    throw ApiException.notFound('route not found');
  }
}
