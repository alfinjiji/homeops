import 'dart:convert';
import 'dart:io';

import 'package:shelf/shelf.dart';

import 'agent_metrics.dart';
import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'media.dart' show mediaVisibleSql;

/// Returns `df -P -B1 <path>` output. Injectable so tests are deterministic.
typedef DfRunner = Future<String> Function(String path);

/// A failing drive can leave df stuck, so give up rather than hang the request.
Future<String> _df(String path) => Process.run('df', ['-P', '-B1', path])
    .then((r) => r.stdout as String)
    .timeout(const Duration(seconds: 5), onTimeout: () => '');

/// True when [path] is a readable file of exactly [size] bytes.
Future<bool> readableFile(String path, int size) async {
  try {
    return await File(path).length() == size;
  } on FileSystemException {
    return false;
  }
}

/// The external storage pool. Layout under `STORAGE_ROOT`:
/// `<disk>/homeops/` is one drive's pool branch (holding `.pool` and
/// `.disk-<disk>` marker files) and `pool/` is the combined view. A marker that
/// cannot be seen means the drive (or pool) is not mounted, whatever the empty
/// directory left behind looks like.
class StoragePool {
  final Config config;
  StoragePool(this.config);

  bool get configured => config.storageRoot.isNotEmpty;
  String get poolDir => '${config.storageRoot}/pool';
  String branchDir(String disk) => '${config.storageRoot}/$disk/homeops';

  bool diskOnline(String disk) => File('${branchDir(disk)}/.disk-$disk').existsSync();

  List<String> get onlineDisks => [for (final d in config.storageDisks) if (diskOnline(d)) d];

  /// `ok`, `degraded` (a drive is missing) or `offline` (nothing to write to).
  String get status {
    if (!configured) return 'ok';
    final online = onlineDisks.length;
    if (online == 0 || !File('$poolDir/.pool').existsSync()) return 'offline';
    return online < config.storageDisks.length ? 'degraded' : 'ok';
  }

  /// Call before writing any file, so nothing lands on the internal disk.
  void requireWritable() {
    if (status == 'offline') throw storageOffline();
  }

  static ApiException storageOffline() =>
      const ApiException(503, 'storage_offline', 'external storage is not available');

  /// Which drive holds [path] (an absolute path inside the pool), if any.
  String? diskOf(String path) {
    if (!configured || !path.startsWith('$poolDir/')) return null;
    final relative = path.substring(poolDir.length + 1);
    for (final d in onlineDisks) {
      if (File('${branchDir(d)}/$relative').existsSync()) return d;
    }
    return null;
  }
}

class _Entry {
  final String id;
  final String type; // photo | video | receipt | backup
  final String name;
  final int size;
  final String? ownerName;
  final DateTime createdAt;
  final String path; // absolute
  const _Entry(this.id, this.type, this.name, this.size, this.ownerName, this.createdAt, this.path);

  /// Newest first, then id, matching the SQL order.
  static int compare(_Entry a, _Entry b) {
    final byTime = b.createdAt.compareTo(a.createdAt);
    return byTime != 0 ? byTime : b.id.compareTo(a.id);
  }
}

const _fileTypes = {'photo', 'video', 'receipt', 'backup'};
const _batch = 200;
const _maxExamined = 2000;

class StorageHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final StoragePool pool;
  final DfRunner df;

  StorageHandler(this.db, this.config, this.auth, {DfRunner? df})
      : pool = StoragePool(config),
        df = df ?? _df;

  /// GET /storage — combined capacity and one entry per drive.
  Future<Response> status(Request req, AuthUser user) async {
    await resolveHousehold(auth, user, null);
    if (!pool.configured) {
      return jsonOk({
        'configured': false,
        'status': 'ok',
        'total_bytes': 0,
        'used_bytes': 0,
        'disks': <Object?>[],
      });
    }
    var total = 0, used = 0;
    final disks = <Map<String, Object?>>[];
    for (final id in config.storageDisks) {
      // df on an unmounted mountpoint would report the internal disk.
      final sizes = pool.diskOnline(id)
          ? parseDf(await df(pool.branchDir(id)))
          : <Map<String, Object?>>[];
      final t = sizes.isEmpty ? null : sizes.first['total_bytes'] as int;
      final u = sizes.isEmpty ? null : sizes.first['used_bytes'] as int;
      total += t ?? 0;
      used += u ?? 0;
      disks.add({'id': id, 'online': pool.diskOnline(id), 'total_bytes': t, 'used_bytes': u});
    }
    return jsonOk({
      'configured': true,
      'status': pool.status,
      'total_bytes': total,
      'used_bytes': used,
      'disks': disks,
    });
  }

  /// Bytes used across the connected drives.
  Future<int> _usedBytes() async {
    var used = 0;
    for (final id in pool.onlineDisks) {
      final sizes = parseDf(await df(pool.branchDir(id)));
      if (sizes.isNotEmpty) used += sizes.first['used_bytes'] as int;
    }
    return used;
  }

  Future<List<(String, int, DateTime)>> _backups() async {
    if (!pool.configured) return const [];
    final dir = Directory('${pool.poolDir}/db-backups');
    final out = <(String, int, DateTime)>[];
    try {
      if (!await dir.exists()) return out;
      await for (final e in dir.list()) {
        if (e is! File) continue;
        final stat = await e.stat();
        out.add((e.uri.pathSegments.last, stat.size, stat.modified.toUtc()));
      }
    } on FileSystemException {
      // The pool went away while listing.
    }
    return out;
  }

  /// GET /storage/usage — space by type (bytes on disk, a shared file counted
  /// once) and by member (what each person uploaded). Totals only, so private
  /// items are counted but never named.
  Future<Response> usage(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final media = await db.query('''
      SELECT kind, count(*) AS n, COALESCE(sum(size_bytes),0) AS bytes FROM (
        SELECT DISTINCT ON (storage_path) kind, size_bytes FROM media_items
        WHERE household_id=@h::uuid AND deleted_at IS NULL ORDER BY storage_path
      ) f GROUP BY kind
    ''', {'h': hid});
    final receipts = await db.queryOne('''
      SELECT count(*) AS n, COALESCE(sum(rf.size_bytes),0) AS bytes FROM receipt_files rf
      JOIN bill_occurrences o ON o.id = rf.bill_occurrence_id
      JOIN bills b ON b.id = o.bill_id WHERE b.household_id=@h::uuid
    ''', {'h': hid});
    final backups = await _backups();
    final members = await db.query('''
      SELECT u.id, u.display_name, count(*) AS n, sum(f.size_bytes) AS bytes FROM (
        SELECT owner_id AS user_id, size_bytes FROM media_items
          WHERE household_id=@h::uuid AND deleted_at IS NULL
        UNION ALL
        SELECT rf.uploaded_by, rf.size_bytes FROM receipt_files rf
          JOIN bill_occurrences o ON o.id = rf.bill_occurrence_id
          JOIN bills b ON b.id = o.bill_id WHERE b.household_id=@h::uuid
      ) f JOIN users u ON u.id = f.user_id
      GROUP BY u.id, u.display_name ORDER BY bytes DESC
    ''', {'h': hid});

    Map<String, Object?> type(String name, int count, int bytes) =>
        {'type': name, 'count': count, 'bytes': bytes};
    final byKind = {for (final r in media) r['kind'] as String: r};
    final byType = [
      for (final k in ['photo', 'video'])
        type(k, asInt(byKind[k]?['n']) ?? 0, asInt(byKind[k]?['bytes']) ?? 0),
      type('receipt', asInt(receipts!['n'])!, asInt(receipts['bytes'])!),
      type('backup', backups.length, backups.fold(0, (sum, b) => sum + b.$2)),
    ];
    if (pool.configured) {
      // Thumbnails, partial uploads, deleted files and filesystem overhead.
      final known = byType.fold(0, (sum, t) => sum + (t['bytes'] as int));
      final other = await _usedBytes() - known;
      byType.add(type('other', 0, other < 0 ? 0 : other));
    }
    return jsonOk({
      'by_type': byType,
      'by_member': [
        for (final m in members)
          {
            'user_id': m['id'].toString(),
            'name': m['display_name'],
            'count': asInt(m['n']),
            'bytes': asInt(m['bytes']),
          }
      ],
    });
  }

  Future<List<_Entry>> _dbEntries(String hid, String me, String? type, (DateTime, String)? after) async {
    final where = <String>[
      if (type != null) 'f.type=@type',
      if (after != null) '(f.created_at, f.id COLLATE "C") < (@at, @cid)',
    ];
    final rows = await db.query('''
      SELECT f.* FROM (
        SELECT m.id::text AS id, m.kind AS type, m.filename AS name, m.size_bytes, m.created_at,
               u.display_name AS owner_name, m.storage_path AS path
          FROM media_items m JOIN users u ON u.id = m.owner_id
          WHERE m.household_id=@h::uuid AND m.deleted_at IS NULL AND ${mediaVisibleSql('m', 'me')}
        UNION ALL
        SELECT rf.id::text, 'receipt', rf.filename, rf.size_bytes, rf.created_at,
               u.display_name, rf.storage_path
          FROM receipt_files rf
          JOIN users u ON u.id = rf.uploaded_by
          JOIN bill_occurrences o ON o.id = rf.bill_occurrence_id
          JOIN bills b ON b.id = o.bill_id
          WHERE b.household_id=@h::uuid
      ) f
      ${where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}'}
      ORDER BY f.created_at DESC, f.id COLLATE "C" DESC
      LIMIT $_batch
    ''', {
      'h': hid,
      'me': me,
      if (type != null) 'type': type,
      if (after != null) ...{'at': after.$1, 'cid': after.$2},
    });
    return [
      for (final r in rows)
        _Entry(
          r['id'].toString(),
          r['type'] as String,
          r['name'] as String,
          asInt(r['size_bytes'])!,
          r['owner_name'] as String?,
          asDateTime(r['created_at'])!.toUtc(),
          // Receipt paths are stored relative to the receipts folder.
          r['type'] == 'receipt' ? '${config.receiptsDir}/${r['path']}' : r['path'] as String,
        )
    ];
  }

  /// GET /storage/files?disk=&type=&cursor= — stored files, newest first.
  /// Database backups are listed for admins only.
  Future<Response> files(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final q = req.url.queryParameters;
    final disk = (q['disk'] ?? '').isEmpty ? null : q['disk'];
    final type = (q['type'] ?? '').isEmpty ? null : q['type'];
    if (disk != null && !config.storageDisks.contains(disk)) {
      throw ApiException.badRequest('unknown disk');
    }
    if (type != null && !_fileTypes.contains(type)) throw ApiException.badRequest('unknown type');
    final limit = (int.tryParse(q['limit'] ?? '') ?? 60).clamp(1, 100);

    var after = _decodeCursor(q['cursor']);
    final admin = await auth.memberRole(hid, user.id) == 'admin';
    final backups = [
      if (admin && (type == null || type == 'backup'))
        for (final b in await _backups())
          _Entry('backup:${b.$1}', 'backup', b.$1, b.$2, null, b.$3, '${pool.poolDir}/db-backups/${b.$1}'),
    ];

    final out = <Map<String, Object?>>[];
    var examined = 0;
    var more = false;
    while (true) {
      final rows = type == 'backup' ? <_Entry>[] : await _dbEntries(hid, user.id, type, after);
      // Only merge backups that sort before the end of a full page of rows.
      final floor = rows.length == _batch ? rows.last : null;
      final from = after;
      final merged = [
        ...rows,
        for (final b in backups)
          if ((from == null || _Entry.compare(b, _Entry(from.$2, '', '', 0, null, from.$1, '')) > 0) &&
              (floor == null || _Entry.compare(b, floor) <= 0))
            b,
      ]..sort(_Entry.compare);
      for (final e in merged) {
        if (out.length == limit || examined == _maxExamined) {
          more = true;
          break;
        }
        examined++;
        after = (e.createdAt, e.id);
        final on = pool.diskOf(e.path);
        if (disk != null && on != disk) continue;
        out.add({
          'id': e.id,
          'type': e.type,
          'name': e.name,
          'size_bytes': e.size,
          'owner_name': e.ownerName,
          'disk_id': on,
          'created_at': e.createdAt.toIso8601String(),
        });
      }
      if (more || floor == null) break;
    }
    return jsonOk({'items': out, 'next_cursor': more ? _encodeCursor(after!) : null});
  }

  static String _encodeCursor((DateTime, String) c) =>
      base64Url.encode(utf8.encode('${c.$1.toIso8601String()}|${c.$2}')).replaceAll('=', '');

  static (DateTime, String)? _decodeCursor(String? cursor) {
    if (cursor == null || cursor.isEmpty) return null;
    try {
      final raw = utf8.decode(base64Url.decode(base64Url.normalize(cursor)));
      final sep = raw.indexOf('|');
      return (DateTime.parse(raw.substring(0, sep)).toUtc(), raw.substring(sep + 1));
    } catch (_) {
      throw ApiException.badRequest('invalid cursor');
    }
  }
}
