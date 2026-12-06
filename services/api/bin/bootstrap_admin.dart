import 'dart:io';

import 'package:args/args.dart';

import '../lib/src/auth_service.dart';
import '../lib/src/config.dart';
import '../lib/src/db.dart';
import '../lib/src/postgres_db.dart';

/// Creates the first household + admin. Refuses when users already exist.
/// Usage: dart run bin/bootstrap_admin.dart --email a@b.c --password *** [--name ...]
Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption('email')
    ..addOption('password')
    ..addOption('name', defaultsTo: 'Admin')
    ..addOption('timezone', defaultsTo: 'UTC')
    ..addOption('currency', defaultsTo: 'INR');
  final r = parser.parse(args);
  final email = (r['email'] as String?) ?? Platform.environment['BOOTSTRAP_ADMIN_EMAIL'];
  final password =
      (r['password'] as String?) ?? Platform.environment['BOOTSTRAP_ADMIN_PASSWORD'];
  if (email == null || password == null) {
    stderr.writeln('usage: bootstrap_admin --email <e> --password <p> [--name --timezone --currency]');
    exitCode = 64;
    return;
  }
  final config = Config.fromEnv(Platform.environment);
  final db = await PostgresDb.open(config.databaseUrl);
  await runMigrations(db, config.migrationsDir);
  final created = await AuthService(db, config).bootstrapIfEmpty(
    email: email,
    password: password,
    displayName: r['name'] as String,
    timezone: r['timezone'] as String,
    currency: (r['currency'] as String).toUpperCase(),
  );
  stdout.writeln(created ? 'bootstrap admin created' : 'users already exist; nothing to do');
  await db.close();
}
