import 'dart:io';

import 'package:args/args.dart';

import '../lib/src/auth_service.dart';
import '../lib/src/config.dart';
import '../lib/src/postgres_db.dart';

/// Resets a user's password and revokes their sessions (operator recovery
/// path — see docs/setup-guide.md). Run inside the api container:
///   docker compose exec api homeops-reset-password --email you@example.com --password '…'
Future<void> main(List<String> args) async {
  final parser = ArgParser()
    ..addOption('email')
    ..addOption('password');
  final r = parser.parse(args);
  final email = r['email'] as String?;
  final password = r['password'] as String?;
  if (email == null || password == null) {
    stderr.writeln('usage: reset_password --email <e> --password <p>');
    exitCode = 64;
    return;
  }
  if (password.length < 8) {
    stderr.writeln('password must be at least 8 characters');
    exitCode = 64;
    return;
  }
  final config = Config.fromEnv(Platform.environment);
  final db = await PostgresDb.open(config.databaseUrl);
  try {
    final ok = await AuthService(db, config).resetPassword(email, password);
    if (!ok) {
      stderr.writeln('no user found with email $email');
      exitCode = 1;
      return;
    }
    stdout.writeln('password reset for $email (all sessions revoked)');
  } finally {
    await db.close();
  }
}
