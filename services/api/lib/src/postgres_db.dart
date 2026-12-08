import 'package:postgres/postgres.dart';

import 'db.dart';

/// Postgres-backed [Db] using package:postgres 3.x.
/// Named parameters in our SQL (`@name`) map to [Sql.named].
class PostgresDb implements Db, RawExec {
  final String _url;
  Connection _conn;
  Future<Connection>? _reopening;
  PostgresDb._(this._url, this._conn);

  static Future<PostgresDb> open(String url) async {
    // HomeOps DBs are on LAN/VPN without TLS termination at Postgres;
    // honour an explicit sslmode in the URL, otherwise disable (the
    // driver otherwise refuses non-SSL servers).
    final uri = Uri.parse(url);
    final effective = uri.queryParameters.containsKey('sslmode')
        ? url
        : uri
            .replace(queryParameters: {...uri.queryParameters, 'sslmode': 'disable'})
            .toString();
    final conn = await Connection.openFromUrl(effective);
    return PostgresDb._(effective, conn);
  }

  Future<void> close() => _conn.close();

  /// The live connection, reopened if the database restarted or dropped it.
  /// Concurrent callers share one reconnect attempt.
  Future<Connection> _connection() async {
    if (_conn.isOpen) return _conn;
    final pending = _reopening ??= Connection.openFromUrl(_url);
    try {
      return _conn = await pending;
    } finally {
      _reopening = null;
    }
  }

  List<Map<String, Object?>> _rows(Result r) => r.map((row) {
        final m = row.toColumnMap();
        return m.map((k, v) => MapEntry(k, _normalize(v)));
      }).toList();

  /// The driver returns some types (e.g. citext) as [UndecodedBytes];
  /// decode them to String at the boundary so handlers never see them.
  static Object? _normalize(Object? v) {
    if (v is UndecodedBytes) return v.asString;
    if (v is List) return v.map(_normalize).toList();
    if (v is Map) return v.map((k, val) => MapEntry(k, _normalize(val)));
    return v;
  }

  Future<List<Map<String, Object?>>> _q(Session s, String sql,
      Map<String, Object?> params) async {
    final res = params.isEmpty
        ? await s.execute(sql)
        : await s.execute(Sql.named(sql), parameters: params);
    return _rows(res);
  }

  @override
  Future<List<Map<String, Object?>>> query(String sql,
      [Map<String, Object?> params = const {}]) async =>
      _q(await _connection(), sql, params);

  @override
  Future<Map<String, Object?>?> queryOne(String sql,
      [Map<String, Object?> params = const {}]) async {
    final rows = await _q(await _connection(), sql, params);
    return rows.isEmpty ? null : rows.first;
  }

  @override
  Future<T> transaction<T>(Future<T> Function(Tx tx) body) async {
    return (await _connection()).runTx<T>((session) async {
      return body(_PgTx(session, this));
    });
  }

  @override
  Future<void> executeRaw(String sql) async {
    for (final stmt in splitSqlStatements(sql)) {
      await (await _connection()).execute(stmt);
    }
  }

  Future<void> _executeRawOn(Session s, String sql) async {
    for (final stmt in splitSqlStatements(sql)) {
      await s.execute(stmt);
    }
  }
}

class _PgTx implements Tx, RawExec {
  final Session _session;
  final PostgresDb _db;
  _PgTx(this._session, this._db);

  @override
  Future<List<Map<String, Object?>>> query(String sql,
          [Map<String, Object?> params = const {}]) =>
      _db._q(_session, sql, params);

  @override
  Future<Map<String, Object?>?> queryOne(String sql,
      [Map<String, Object?> params = const {}]) async {
    final rows = await query(sql, params);
    return rows.isEmpty ? null : rows.first;
  }

  @override
  Future<int> execute(String sql, [Map<String, Object?> params = const {}]) async {
    final res = params.isEmpty
        ? await _session.execute(sql)
        : await _session.execute(Sql.named(sql), parameters: params);
    return res.affectedRows;
  }

  @override
  Future<void> executeRaw(String sql) => _db._executeRawOn(_session, sql);
}

/// Splits a SQL script into statements on top-level semicolons, respecting
/// single-quoted strings, -- line comments, /* */ block comments and
/// dollar-quoted blocks ($$...$$ / $tag$...$tag$). Empty statements dropped.
List<String> splitSqlStatements(String sql) {
  final out = <String>[];
  final buf = StringBuffer();
  var i = 0;
  final n = sql.length;

  void flush() {
    final s = buf.toString().trim();
    if (s.isNotEmpty) out.add(s);
    buf.clear();
  }

  while (i < n) {
    final ch = sql[i];
    // line comment
    if (ch == '-' && i + 1 < n && sql[i + 1] == '-') {
      while (i < n && sql[i] != '\n') {
        buf.write(sql[i]);
        i++;
      }
      continue;
    }
    // block comment
    if (ch == '/' && i + 1 < n && sql[i + 1] == '*') {
      buf.write('/*');
      i += 2;
      while (i < n && !(sql[i] == '*' && i + 1 < n && sql[i + 1] == '/')) {
        buf.write(sql[i]);
        i++;
      }
      if (i < n) {
        buf.write('*/');
        i += 2;
      }
      continue;
    }
    // single-quoted string ('' is an escaped quote)
    if (ch == "'") {
      buf.write(ch);
      i++;
      while (i < n) {
        buf.write(sql[i]);
        if (sql[i] == "'") {
          if (i + 1 < n && sql[i + 1] == "'") {
            buf.write("'");
            i += 2;
            continue;
          }
          i++;
          break;
        }
        i++;
      }
      continue;
    }
    // dollar quoting $tag$ ... $tag$
    if (ch == r'$') {
      var j = i + 1;
      while (j < n && (RegExp(r'[A-Za-z0-9_]').hasMatch(sql[j]))) {
        j++;
      }
      if (j < n && sql[j] == r'$') {
        final tag = sql.substring(i, j + 1);
        final end = sql.indexOf(tag, j + 1);
        if (end >= 0) {
          buf.write(sql.substring(i, end + tag.length));
          i = end + tag.length;
          continue;
        }
      }
      buf.write(ch);
      i++;
      continue;
    }
    if (ch == ';') {
      flush();
      i++;
      continue;
    }
    buf.write(ch);
    i++;
  }
  flush();
  return out;
}
