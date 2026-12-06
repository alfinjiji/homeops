import 'dart:io';

/// Database abstraction used by all repositories/handlers.
/// Named parameters (`@name`) keep SQL injection impossible by construction
/// and let handlers stay independent of the concrete `postgres` package API.
abstract class Db {
  Future<List<Map<String, Object?>>> query(String sql,
      [Map<String, Object?> params = const {}]);

  Future<Map<String, Object?>?> queryOne(String sql,
      [Map<String, Object?> params = const {}]);

  /// Runs [body] in a transaction; any throw rolls back.
  Future<T> transaction<T>(Future<T> Function(Tx tx) body);
}

abstract class Tx {
  Future<List<Map<String, Object?>>> query(String sql,
      [Map<String, Object?> params = const {}]);
  Future<Map<String, Object?>?> queryOne(String sql,
      [Map<String, Object?> params = const {}]);
  Future<int> execute(String sql, [Map<String, Object?> params = const {}]);
}

/// Applies `migrationsDir/*.sql` in filename order, each exactly once,
/// tracked in `schema_migrations`. Each file runs in its own transaction.
Future<void> runMigrations(Db db, String migrationsDir) async {
  await _execRaw(db, '''
    CREATE TABLE IF NOT EXISTS schema_migrations (
      version text PRIMARY KEY,
      applied_at timestamptz NOT NULL DEFAULT now()
    )''');
  final applied = {
    for (final r in await db.query('SELECT version FROM schema_migrations'))
      r['version'] as String
  };
  final files = Directory(migrationsDir)
      .listSync()
      .whereType<File>()
      .where((f) => f.path.endsWith('.sql'))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  for (final f in files) {
    final name = f.uri.pathSegments.last;
    if (applied.contains(name)) continue;
    final sql = f.readAsStringSync();
    await db.transaction<void>((tx) async {
      await _execTx(tx, sql);
      await tx.execute(
          'INSERT INTO schema_migrations(version) VALUES (@v)', {'v': name});
    });
  }
}

// Migration files may contain several statements; the postgres package
// executes a multi-statement string as one query. These helpers delegate to
// the concrete adapters (PostgresDb / _PgTx in postgres_db.dart).
Future<void> _execRaw(Db db, String sql) async {
  if (db is RawExec) {
    await (db as RawExec).executeRaw(sql);
  } else {
    throw StateError('Db adapter must implement RawExec for migrations');
  }
}

Future<void> _execTx(Tx tx, String sql) async {
  if (tx is RawExec) {
    await (tx as RawExec).executeRaw(sql);
  } else {
    throw StateError('Tx adapter must implement RawExec for migrations');
  }
}

/// Implemented by the Postgres adapters so migrations can run raw multi-
/// statement SQL without going through row mapping.
abstract class RawExec {
  Future<void> executeRaw(String sql);
}
