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
import 'devices.dart';
import 'host_health.dart';
import 'media.dart';
import 'notes_reminders.dart';
import 'security.dart';
import 'usage.dart';
import 'server_handler.dart';
import 'storage.dart';
import 'server_update.dart';
import 'system.dart';
import 'terminal.dart';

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
  final DevicesHandler devices;
  final MediaHandler media;
  final HostHealthHandler hostHealth;
  final UsageHandler usage;
  final StorageHandler storage;
  final SystemHandler system;
  final ServerUpdateHandler serverUpdate;
  final TerminalHandler terminal;

  HomeOpsApp(Config config, Db db,
      {DockerClient? dockerClient,
      TailscaleClient? tailscale,
      DfRunner? df,
      TerminalBackend? terminalBackend,
      TerminalLimits terminalLimits = const TerminalLimits()})
      : this._(config, db, ProcessStore(), terminalBackend, terminalLimits,
            dockerClient: dockerClient, tailscale: tailscale, df: df);

  HomeOpsApp._(this.config, this.db, ProcessStore processes, TerminalBackend? terminalBackend,
      TerminalLimits terminalLimits,
      {DockerClient? dockerClient, TailscaleClient? tailscale, DfRunner? df})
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
                HttpDockerClient(Uri.parse(config.dockerApiUrl))),
        devices = DevicesHandler(db, config, AuthService(db, config),
            tailscale ?? _tailscaleFromConfig(config)),
        media = MediaHandler(db, config, AuthService(db, config)),
        hostHealth = HostHealthHandler(db, config, AuthService(db, config), processes),
        system = SystemHandler(db, config, AuthService(db, config), processes),
        serverUpdate = ServerUpdateHandler(db, config, AuthService(db, config)),
        terminal = TerminalHandler(db, config, AuthService(db, config),
            backend: terminalBackend, limits: terminalLimits),
        usage = UsageHandler(db, AuthService(db, config)),
        storage = StorageHandler(db, config, AuthService(db, config), df: df);

  static TailscaleClient? _tailscaleFromConfig(Config c) {
    final id = c.tailscaleClientId, secret = c.tailscaleClientSecret;
    if (id == null || secret == null) return null;
    return HttpTailscaleClient(id, secret, tailnet: c.tailnet);
  }

  AuthService get _auth => bills.auth;
  final _inviteLimiter = RateLimiter(maxAttempts: 10);

  Future<Response> call(Request req) async {
    try {
      final res = await _dispatch(req);
      return _secure(res);
    } on HijackException {
      // A WebSocket upgrade took over the connection: not an error.
      rethrow;
    } on ApiException catch (e) {
      return _secure(problem(e));
    } on ServerException catch (e, st) {
      final mapped = _fromDatabase(e);
      if (mapped != null) return _secure(problem(mapped));
      stderr.writeln('database error: $e\n$st');
      return _secure(problem(ApiException.internal('internal error')));
    } catch (e, st) {
      stderr.writeln('unhandled: $e\n$st');
      return _secure(problem(ApiException.internal('internal error')));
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

  /// No CORS headers: the apps are native or served from this same origin, so
  /// no other website has a reason to call the API from a browser.
  Response _secure(Response r) => r.change(headers: {
        'x-content-type-options': 'nosniff',
        if (!r.headers.containsKey('cache-control')) 'cache-control': 'no-store',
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
      final ip = clientIp(req);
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
      // Hashing a password is deliberately slow; do not let it be spammed.
      if (!_inviteLimiter.allow(clientIp(req), DateTime.now().toUtc())) {
        throw ApiException.tooManyRequests();
      }
      final b = await readJsonBody(req);
      final res = await _auth.acceptInvite(
        reqString(b, 'code'),
        reqString(b, 'display_name'),
        reqString(b, 'password'),
      );
      return jsonOk(res.toJson(), status: 201);
    }

    // Device pairing exchanges a single-use code, so it is public too.
    if (seg.length == 2 && seg[0] == 'devices' && seg[1] == 'pair' && m == 'POST') {
      return devices.pair(req);
    }
    // The host agent authenticates with its own token, not a user session.
    if (seg.length == 2 && seg[0] == 'agent' && seg[1] == 'samples' && m == 'POST') {
      return hostHealth.ingest(req);
    }

    // The terminal's WebSocket carries a single-use ticket instead of a header.
    if (seg.length == 3 && seg[0] == 'server' && seg[1] == 'terminal' &&
        seg[2] == 'socket' && m == 'GET') {
      return terminal.socket(req);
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
        if (seg.length == 3 && seg[2] == 'payments' && m == 'POST') {
          return bills.recordPayment(req, user, seg[1]);
        }
        if (seg.length == 5 && seg[2] == 'occurrences' && seg[4] == 'payment' && m == 'DELETE') {
          return bills.removePayment(req, user, seg[1], seg[3]);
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
      case 'storage':
        if (seg.length == 1 && m == 'GET') return storage.status(req, user);
        if (seg.length == 2 && m == 'GET') {
          if (seg[1] == 'usage') return storage.usage(req, user);
          if (seg[1] == 'files') return storage.files(req, user);
        }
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
        if (seg.length == 2 && seg[1] == 'health' && m == 'GET') {
          return hostHealth.health(req, user);
        }
        if (seg.length == 2 && seg[1] == 'system' && m == 'GET') {
          return system.system(req, user);
        }
        if (seg.length == 2 && seg[1] == 'network' && m == 'GET') {
          return system.network(req, user);
        }
        if (seg.length == 2 && seg[1] == 'tasks' && m == 'GET') {
          return system.tasks(req, user);
        }
        if (seg.length == 2 && seg[1] == 'cleanup' && m == 'POST') {
          return system.cleanup(req, user);
        }
        if (seg.length == 2 && seg[1] == 'update' && m == 'GET') {
          return serverUpdate.read(req, user);
        }
        if (seg.length == 2 && seg[1] == 'update' && m == 'POST') {
          return serverUpdate.request(req, user);
        }
        if (seg.length == 3 && seg[1] == 'terminal' && seg[2] == 'tickets' && m == 'POST') {
          return terminal.ticket(req, user);
        }
        break;
      case 'devices':
        if (seg.length == 2 && seg[1] == 'connection' && m == 'GET') {
          return devices.connection(req, user);
        }
        if (seg.length == 1 && m == 'GET') return devices.list(req, user);
        if (seg.length == 2 && seg[1] == 'pairing' && m == 'POST') {
          return devices.createPairing(req, user);
        }
        if (seg.length == 2 && m == 'DELETE') return devices.revoke(req, user, seg[1]);
        break;
      case 'media':
        if (seg.length == 1 && m == 'GET') return media.list(req, user);
        if (seg.length == 2 && seg[1] == 'summary' && m == 'GET') {
          return media.summary(req, user);
        }
        if (seg.length == 2 && seg[1] == 'verify' && m == 'POST') {
          return media.verify(req, user);
        }
        if (seg.length == 2 && seg[1] == 'settings') {
          if (m == 'GET') return media.getSettings(req, user);
          if (m == 'PATCH') return media.patchSettings(req, user);
        }
        if (seg.length == 2 && seg[1] == 'uploads' && m == 'POST') {
          return media.createUpload(req, user);
        }
        if (seg.length == 3 && seg[1] == 'uploads') {
          if (m == 'GET') return media.uploadStatus(req, user, seg[2]);
          if (m == 'PATCH') return media.appendChunk(req, user, seg[2]);
        }
        if (seg.length == 4 && seg[1] == 'uploads' && seg[3] == 'complete' && m == 'POST') {
          return media.complete(req, user, seg[2]);
        }
        if (seg.length == 2) {
          if (m == 'GET') return media.getOne(req, user, seg[1]);
          if (m == 'PATCH') return media.patch(req, user, seg[1]);
          if (m == 'DELETE') return media.delete(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'file' && m == 'GET') {
          return media.file(req, user, seg[1]);
        }
        if (seg.length == 3 && seg[2] == 'thumb' && m == 'GET') {
          return media.thumb(req, user, seg[1]);
        }
        break;
      case 'usage':
        if (seg.length == 2 && seg[1] == 'metrics') {
          if (m == 'GET') return usage.list(req, user);
          if (m == 'POST') return usage.create(req, user);
        }
        if (seg.length == 3 && seg[1] == 'metrics') {
          if (m == 'PATCH') return usage.patch(req, user, seg[2]);
          if (m == 'DELETE') return usage.delete(req, user, seg[2]);
        }
        if (seg.length == 4 && seg[1] == 'metrics' && seg[3] == 'series' && m == 'GET') {
          return usage.series(req, user, seg[2]);
        }
        if (seg.length == 4 && seg[1] == 'metrics' && seg[3] == 'readings' && m == 'POST') {
          return usage.addReading(req, user, seg[2]);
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
