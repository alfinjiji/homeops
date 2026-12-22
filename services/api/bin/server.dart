import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf_io.dart' as shelf_io;

import '../lib/src/app.dart';
import '../lib/src/auth_service.dart';
import '../lib/src/config.dart';
import '../lib/src/db.dart';
import '../lib/src/host_alerts.dart';
import '../lib/src/host_health.dart';
import '../lib/src/usage.dart';
import '../lib/src/docker_client.dart';
import '../lib/src/mailer.dart';
import '../lib/src/postgres_db.dart';
import '../lib/src/server_poller.dart';
import '../lib/src/telegram.dart';
import '../lib/src/workers.dart';

Future<void> main(List<String> args) async {
  final config = Config.fromEnv(Platform.environment);
  final db = await PostgresDb.open(config.databaseUrl);
  await runMigrations(db, config.migrationsDir);

  final auth = AuthService(db, config);
  // Compose passes unset variables as empty strings.
  if ((config.bootstrapEmail?.trim().isNotEmpty ?? false) &&
      (config.bootstrapPassword?.length ?? 0) >= 8) {
    final created = await auth.bootstrapIfEmpty(
      email: config.bootstrapEmail!,
      password: config.bootstrapPassword!,
      displayName: config.bootstrapDisplayName ?? 'Admin',
      timezone: config.defaultTimezone,
      currency: config.defaultCurrency,
    );
    stderr.writeln(created ? 'bootstrap admin created' : 'bootstrap skipped (users exist)');
  }

  TelegramBot? telegram;
  if (config.telegramBotToken != null && config.telegramBotToken!.isNotEmpty) {
    telegram = HttpTelegramBot(config.telegramBotToken!);
    unawaited(telegramLoop(db, telegram));
  }

  final Mailer? mailer = config.smtpHost == null
      ? null
      : SmtpMailer(
          host: config.smtpHost!,
          port: config.smtpPort,
          username: config.smtpUser,
          password: config.smtpPassword,
          from: config.smtpFrom,
        );

  Future<void> tick() async {
    try {
      await runServerAlerts(db, config);
    } catch (e, st) {
      stderr.writeln('server alerts failed: $e\n$st');
    }
    try {
      await runReminderTick(db, telegram: telegram, mailer: mailer);
    } catch (e, st) {
      stderr.writeln('reminder tick failed: $e\n$st');
    }
  }

  unawaited(tick());
  Timer.periodic(const Duration(minutes: 1), (_) => unawaited(tick()));

  // Phase 2: Docker snapshot poller (15s) via docker-socket-proxy.
  // Disabled when DOCKER_API_URL is empty or 'none' (e.g. in tests).
  if (config.dockerApiUrl.isNotEmpty && config.dockerApiUrl != 'none') {
    final poller = ServerPoller(
        db, HttpDockerClient(Uri.parse(config.dockerApiUrl)), config);
    Future<void> poll() async {
      try {
        await poller.pollOnce();
      } catch (e, st) {
        stderr.writeln('docker poll failed: $e\n$st');
      }
    }

    unawaited(poll());
    Timer.periodic(const Duration(seconds: 15), (_) => unawaited(poll()));
  }

  // Phases 5-6 housekeeping: plug energy readings (60 s), sample roll-up and
  // abandoned-upload cleanup (hourly). Failures are logged, never fatal.
  Future<void> guarded(String what, Future<Object?> Function() job) async {
    try {
      await job();
    } catch (e, st) {
      stderr.writeln('$what failed: $e\n$st');
    }
  }

  Timer.periodic(const Duration(seconds: 60), (_) => unawaited(guarded('plug poll', () => pollPlugs(db))));
  final app = HomeOpsApp(config, db);
  Timer.periodic(const Duration(hours: 1), (_) {
    unawaited(guarded('sample rollup', () => rollupHostSamples(db)));
    unawaited(guarded('upload cleanup', () => app.media.purgeExpiredUploads()));
  });
  final server = await shelf_io.serve(app.call, config.bindAddress, config.port);
  stderr.writeln(
      'homeops-api ${apiVersion} listening on ${server.address.host}:${server.port}');
}
