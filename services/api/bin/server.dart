import 'dart:async';
import 'dart:io';

import 'package:shelf/shelf_io.dart' as shelf_io;

import '../lib/src/app.dart';
import '../lib/src/auth_service.dart';
import '../lib/src/config.dart';
import '../lib/src/db.dart';
import '../lib/src/postgres_db.dart';
import '../lib/src/telegram.dart';
import '../lib/src/workers.dart';

Future<void> main(List<String> args) async {
  final config = Config.fromEnv(Platform.environment);
  final db = await PostgresDb.open(config.databaseUrl);
  await runMigrations(db, config.migrationsDir);

  final auth = AuthService(db, config);
  if (config.bootstrapEmail != null && config.bootstrapPassword != null) {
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

  Future<void> tick() async {
    try {
      await runReminderTick(db, telegram: telegram);
    } catch (e, st) {
      stderr.writeln('reminder tick failed: $e\n$st');
    }
  }

  unawaited(tick());
  Timer.periodic(const Duration(minutes: 1), (_) => unawaited(tick()));

  final app = HomeOpsApp(config, db);
  final server = await shelf_io.serve(app.call, config.bindAddress, config.port);
  stderr.writeln(
      'homeops-api ${apiVersion} listening on ${server.address.host}:${server.port}');
}
