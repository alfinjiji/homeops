import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart' as img;
import 'package:shelf/shelf.dart';

import 'auth_service.dart';
import 'common.dart';
import 'config.dart';
import 'db.dart';
import 'errors.dart';
import 'helpers.dart';
import 'storage.dart';

const maxMediaBytes = 8 * 1024 * 1024 * 1024; // 8 GiB per file
const maxChunkBytes = 32 * 1024 * 1024;
const recommendedChunkBytes = 4 * 1024 * 1024;
const uploadTtl = Duration(days: 3);
const _maxThumbSourceBytes = 40 * 1024 * 1024;

final _sha256Re = RegExp(r'^[0-9a-f]{64}$');

/// Visibility rule — the single source of truth for who can see a media row.
/// Shared items are visible to the whole household; private items only to
/// their owner. Admins get no exception. Every media query must use this.
String mediaVisibleSql(String alias, String meParam) =>
    "($alias.visibility = 'shared' OR $alias.owner_id = @$meParam::uuid)";

/// Photo and video types. SVG is excluded: it is a document that can run
/// scripts, not a photo.
bool isBackupMime(String mime) => RegExp(
        r'^(image/(jpeg|png|gif|webp|heic|heif|avif|bmp|tiff|x-adobe-dng|x-canon-cr2|x-canon-cr3|x-nikon-nef|x-sony-arw)|video/[a-z0-9.+-]+)$')
    .hasMatch(mime);

String _safeName(String name) {
  final cleaned = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  final trimmed = cleaned.length > 100 ? cleaned.substring(cleaned.length - 100) : cleaned;
  return trimmed.isEmpty ? 'file' : trimmed;
}

class MediaHandler {
  final Db db;
  final Config config;
  final AuthService auth;
  final Set<String> _busyUploads = {};
  final StoragePool pool;

  MediaHandler(this.db, this.config, this.auth) : pool = StoragePool(config);

  String get _uploadsDir => '${config.mediaDir}/uploads';
  String get _libraryDir => '${config.mediaDir}/library';
  String get _thumbsDir => '${config.mediaDir}/thumbs';

  Map<String, Object?> _json(Map<String, Object?> r) => {
        'id': r['id'].toString(),
        'owner_id': r['owner_id'].toString(),
        'owner_name': r['owner_name'],
        'filename': r['filename'],
        'mime': r['mime'],
        'kind': r['kind'],
        'sha256': r['sha256'],
        'size_bytes': asInt(r['size_bytes']),
        'taken_at': asDateTime(r['taken_at'])?.toIso8601String(),
        'folder': r['source_folder'],
        'visibility': r['visibility'],
        'created_at': asDateTime(r['created_at'])?.toIso8601String(),
      };

  // ------------------------------------------------------------- uploads

  /// POST /media/uploads — starts (or resumes) an upload, or reports that the
  /// file is already stored so the client can skip it.
  Future<Response> createUpload(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final b = await readJsonBody(req);
    final sha = reqString(b, 'sha256').toLowerCase();
    if (!_sha256Re.hasMatch(sha)) {
      throw ApiException.unprocessable('sha256 must be 64 hex characters', {'sha256': 'invalid'});
    }
    final size = b['size_bytes'];
    if (size is! int || size < 0 || size > maxMediaBytes) {
      throw ApiException.unprocessable('size_bytes is invalid', {'size_bytes': 'invalid'});
    }
    final filename = reqString(b, 'filename');
    final mime = reqString(b, 'mime').toLowerCase();
    if (!isBackupMime(mime)) {
      throw ApiException.unprocessable('only photos and videos can be backed up', {'mime': 'unsupported'});
    }
    final taken = DateTime.tryParse(reqString(b, 'taken_at'))?.toUtc();
    if (taken == null) {
      throw ApiException.unprocessable('taken_at must be an ISO-8601 time', {'taken_at': 'invalid'});
    }
    final folder = optString(b, 'folder');
    var visibility = optString(b, 'visibility');
    if (visibility != null && visibility != 'shared' && visibility != 'private') {
      throw ApiException.unprocessable('visibility must be shared or private', {'visibility': 'invalid'});
    }
    visibility ??= (await db.queryOne(
                'SELECT media_default_private FROM users WHERE id=@u::uuid', {'u': user.id}))?['media_default_private'] ==
            true
        ? 'private'
        : 'shared';
    var deviceId = optString(b, 'device_id');
    if (deviceId != null &&
        await db.queryOne('SELECT 1 AS x FROM devices WHERE id=@d::uuid AND user_id=@u::uuid',
                {'d': deviceId, 'u': user.id}) ==
            null) {
      deviceId = null; // not this person's device
    }

    final existing = await db.queryOne('''
      SELECT id, storage_path, size_bytes FROM media_items
      WHERE household_id=@h::uuid AND owner_id=@u::uuid AND sha256=@s AND deleted_at IS NULL
    ''', {'h': hid, 'u': user.id, 's': sha});
    if (existing != null) {
      if (await readableFile(existing['storage_path'] as String, asInt(existing['size_bytes'])!)) {
        return jsonOk({'status': 'exists', 'id': existing['id'].toString()});
      }
      // It may be on a missing drive. With every drive present it is really
      // gone, so accept it again.
      if (pool.status != 'ok') throw StoragePool.storageOffline();
    }
    pool.requireWritable();

    final meta = {
      'filename': filename,
      'mime': mime,
      'taken_at': taken.toIso8601String(),
      'folder': folder,
      'visibility': visibility,
    };
    final resumable = await db.queryOne('''
      UPDATE media_uploads SET meta=@m::jsonb, expires_at=@exp
      WHERE owner_id=@u::uuid AND sha256=@s AND size_bytes=@z
      RETURNING id, received_bytes, temp_path
    ''', {
      'u': user.id,
      's': sha,
      'z': size,
      'm': jsonEncode(meta),
      'exp': DateTime.now().toUtc().add(uploadTtl),
    });
    if (resumable != null) {
      return jsonOk({
        'status': 'resumable',
        'upload_id': resumable['id'].toString(),
        'offset': await _usableOffset(resumable),
        'chunk_size': recommendedChunkBytes,
      });
    }
    // A leftover upload for the same hash but a different size is stale.
    await _dropUploads(
        await db.query('SELECT id, temp_path FROM media_uploads WHERE owner_id=@u::uuid AND sha256=@s',
            {'u': user.id, 's': sha}));

    await Directory(_uploadsDir).create(recursive: true);
    final row = await db.queryOne('''
      INSERT INTO media_uploads(household_id, owner_id, device_id, sha256, size_bytes, meta, temp_path, expires_at)
      VALUES (@h::uuid, @u::uuid, @d::uuid, @s, @z, @m::jsonb, 'pending', @exp)
      RETURNING id
    ''', {
      'h': hid,
      'u': user.id,
      'd': deviceId,
      's': sha,
      'z': size,
      'm': jsonEncode(meta),
      'exp': DateTime.now().toUtc().add(uploadTtl),
    });
    final id = row!['id'].toString();
    final path = '$_uploadsDir/$id.part';
    await File(path).create();
    await db.query('UPDATE media_uploads SET temp_path=@p WHERE id=@id::uuid', {'p': path, 'id': id});
    return jsonOk({
      'status': 'created',
      'upload_id': id,
      'offset': 0,
      'chunk_size': recommendedChunkBytes,
    }, status: 201);
  }

  /// The offset an upload can resume from. A partial file on a drive that has
  /// since gone missing cannot be continued, so it starts again from zero.
  Future<int> _usableOffset(Map<String, Object?> upload) async {
    final received = asInt(upload['received_bytes'])!;
    if (received == 0) return 0;
    final file = File(upload['temp_path'] as String);
    if (await file.exists() && await file.length() >= received) return received;
    await db.query('UPDATE media_uploads SET received_bytes=0 WHERE id=@id::uuid',
        {'id': upload['id'].toString()});
    return 0;
  }

  Future<Map<String, Object?>> _ownUpload(AuthUser user, String id) async {
    final row = await db.queryOne(
        'SELECT * FROM media_uploads WHERE id=@id::uuid AND owner_id=@u::uuid',
        {'id': id, 'u': user.id});
    if (row == null) throw ApiException.notFound('upload not found');
    return row;
  }

  /// GET /media/uploads/{id} — where to resume from.
  Future<Response> uploadStatus(Request req, AuthUser user, String id) async {
    final u = await _ownUpload(user, id);
    return jsonOk({'upload_id': id, 'offset': asInt(u['received_bytes']), 'size_bytes': asInt(u['size_bytes'])});
  }

  /// PATCH /media/uploads/{id} — appends one chunk at `Upload-Offset`.
  Future<Response> appendChunk(Request req, AuthUser user, String id) async {
    final u = await _ownUpload(user, id);
    pool.requireWritable();
    final received = await _usableOffset(u);
    final size = asInt(u['size_bytes'])!;
    final offset = int.tryParse(req.headers['upload-offset'] ?? '');
    if (offset == null || offset < 0) {
      throw ApiException.badRequest('Upload-Offset header is required');
    }
    if (offset != received) {
      throw ApiException(409, 'offset_mismatch', 'upload is at a different offset', {'offset': received});
    }
    if (!_busyUploads.add(id)) {
      throw ApiException.conflict('another chunk of this upload is in progress');
    }
    try {
      final file = File(u['temp_path'] as String);
      await file.parent.create(recursive: true);
      final raf = await file.open(mode: FileMode.append);
      var written = 0;
      try {
        await raf.truncate(received); // drop any partial write from a crash
        await for (final part in req.read()) {
          written += part.length;
          if (written > maxChunkBytes || received + written > size) {
            throw ApiException(413, 'too_large', 'chunk exceeds the declared size');
          }
          await raf.writeFrom(part);
        }
      } catch (_) {
        await raf.truncate(received);
        rethrow;
      } finally {
        await raf.close();
      }
      final next = received + written;
      await db.query(
          'UPDATE media_uploads SET received_bytes=@n, expires_at=@e WHERE id=@id::uuid',
          {'n': next, 'id': id, 'e': DateTime.now().toUtc().add(uploadTtl)});
      return jsonOk({'offset': next});
    } finally {
      _busyUploads.remove(id);
    }
  }

  Future<void> _dropUploads(List<Map<String, Object?>> rows) async {
    for (final r in rows) {
      try {
        await File(r['temp_path'].toString()).delete();
      } catch (_) {}
      await db.query('DELETE FROM media_uploads WHERE id=@id::uuid', {'id': r['id'].toString()});
    }
  }

  /// POST /media/uploads/{id}/complete — verifies size and SHA-256, then
  /// files the original (byte-identical) into the library.
  Future<Response> complete(Request req, AuthUser user, String id) async {
    final u = await _ownUpload(user, id);
    pool.requireWritable();
    final size = asInt(u['size_bytes'])!;
    final received = await _usableOffset(u);
    if (received != size) {
      throw ApiException(409, 'incomplete', 'upload is not complete', {'offset': received});
    }
    if (!_busyUploads.add(id)) {
      throw ApiException.conflict('upload is being processed');
    }
    try {
      final temp = File(u['temp_path'] as String);
      final digest = await sha256.bind(temp.openRead()).first;
      if (digest.toString() != u['sha256']) {
        await _dropUploads([u]);
        throw ApiException(422, 'checksum_mismatch', 'file content does not match its SHA-256',
            {'sha256': 'mismatch'});
      }
      final meta = (u['meta'] is String ? jsonDecode(u['meta'] as String) : u['meta']) as Map;
      final taken = DateTime.parse(meta['taken_at'].toString()).toUtc();
      final dir = '$_libraryDir/${u['household_id']}/${taken.year}/${taken.month.toString().padLeft(2, '0')}';
      await Directory(dir).create(recursive: true);
      // The same bytes uploaded by another member are stored once. This runs
      // only after the uploader has proved they hold the file, so a hash alone
      // never grants access to someone else's private item.
      var finalPath = await _storedCopy(u['household_id'].toString(), u['sha256'] as String, size);
      if (finalPath != null) {
        await temp.delete();
      } else {
        finalPath = '$dir/${(u['sha256'] as String).substring(0, 16)}_${_safeName(meta['filename'].toString())}';
        try {
          await temp.rename(finalPath);
        } on FileSystemException {
          await temp.copy(finalPath);
          await temp.delete();
        }
      }
      final mime = meta['mime'].toString();
      final row = await db.queryOne('''
        INSERT INTO media_items(household_id, owner_id, device_id, sha256, filename, mime, kind,
                                size_bytes, taken_at, source_folder, visibility, storage_path)
        VALUES (@h::uuid, @u::uuid, @d::uuid, @s, @fn, @mime, @kind, @z, @t, @f, @v, @p)
        ON CONFLICT (household_id, owner_id, sha256) DO UPDATE
          SET deleted_at = NULL, visibility = EXCLUDED.visibility, storage_path = EXCLUDED.storage_path
        RETURNING *
      ''', {
        'h': u['household_id'].toString(),
        'u': user.id,
        'd': u['device_id']?.toString(),
        's': u['sha256'],
        'fn': meta['filename'].toString(),
        'mime': mime,
        'kind': mime.startsWith('video/') ? 'video' : 'photo',
        'z': size,
        't': taken,
        'f': meta['folder']?.toString(),
        'v': meta['visibility'].toString(),
        'p': finalPath,
      });
      await db.query('DELETE FROM media_uploads WHERE id=@id::uuid', {'id': id});
      if (u['device_id'] != null) {
        await db.query('UPDATE devices SET last_seen_at=now() WHERE id=@d::uuid', {'d': u['device_id'].toString()});
      }
      return jsonOk(_json({...row!, 'owner_name': user.displayName}), status: 201);
    } finally {
      _busyUploads.remove(id);
    }
  }

  Future<String?> _storedCopy(String household, String sha, int size) async {
    final rows = await db.query(
        'SELECT DISTINCT storage_path FROM media_items WHERE household_id=@h::uuid AND sha256=@s',
        {'h': household, 's': sha});
    for (final r in rows) {
      final path = r['storage_path'] as String;
      if (await readableFile(path, size)) return path;
    }
    return null;
  }

  /// Removes uploads nobody finished (called from a timer).
  Future<int> purgeExpiredUploads() async {
    // Partial files on a missing drive could not be removed yet.
    if (pool.status != 'ok') return 0;
    final rows = await db.query(
        'SELECT id, temp_path FROM media_uploads WHERE expires_at < now()');
    await _dropUploads(rows);
    return rows.length;
  }

  // ------------------------------------------------------------- library

  /// GET /media — newest first, keyset paged, never includes other users'
  /// private items.
  Future<Response> list(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final q = req.url.queryParameters;
    final limit = (int.tryParse(q['limit'] ?? '') ?? 60).clamp(1, 200);
    final where = <String>[
      'm.household_id=@h::uuid',
      'm.deleted_at IS NULL',
      mediaVisibleSql('m', 'me'),
    ];
    final params = <String, Object?>{'h': hid, 'me': user.id, 'lim': limit + 1};
    if (q['folder'] != null && q['folder']!.isNotEmpty) {
      where.add('m.source_folder=@folder');
      params['folder'] = q['folder'];
    }
    if (q['owner'] == 'me') where.add('m.owner_id=@me::uuid');
    if (q['kind'] == 'photo' || q['kind'] == 'video') {
      where.add('m.kind=@kind');
      params['kind'] = q['kind'];
    }
    final from = q['from'] == null ? null : DateTime.tryParse(q['from']!)?.toUtc();
    final to = q['to'] == null ? null : DateTime.tryParse(q['to']!)?.toUtc();
    if (from != null) {
      where.add('m.taken_at >= @from');
      params['from'] = from;
    }
    if (to != null) {
      where.add('m.taken_at < @to');
      params['to'] = to;
    }
    final cursor = q['cursor'];
    if (cursor != null && cursor.isNotEmpty) {
      try {
        final raw = utf8.decode(base64Url.decode(base64Url.normalize(cursor)));
        final sep = raw.indexOf('|');
        final at = DateTime.parse(raw.substring(0, sep)).toUtc();
        final cid = raw.substring(sep + 1);
        if (!RegExp(r'^[0-9a-f-]{36}$').hasMatch(cid)) throw const FormatException();
        where.add('(m.taken_at, m.id) < (@cat, @cid::uuid)');
        params['cat'] = at;
        params['cid'] = cid;
      } catch (_) {
        throw ApiException.badRequest('invalid cursor');
      }
    }
    final rows = await db.query('''
      SELECT m.*, u.display_name AS owner_name FROM media_items m
      JOIN users u ON u.id = m.owner_id
      WHERE ${where.join(' AND ')}
      ORDER BY m.taken_at DESC, m.id DESC LIMIT @lim
    ''', params);
    final more = rows.length > limit;
    final page = more ? rows.sublist(0, limit) : rows;
    String? next;
    if (more) {
      final last = page.last;
      next = base64Url
          .encode(utf8.encode('${asDateTime(last['taken_at'])!.toUtc().toIso8601String()}|${last['id']}'))
          .replaceAll('=', '');
    }
    return jsonOk({'items': page.map(_json).toList(), 'next_cursor': next});
  }

  /// GET /media/summary — counts and folders for the gallery header/chips.
  Future<Response> summary(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final p = {'h': hid, 'me': user.id};
    final total = await db.queryOne('''
      SELECT count(*) AS n, COALESCE(sum(size_bytes),0) AS bytes FROM media_items m
      WHERE m.household_id=@h::uuid AND m.deleted_at IS NULL AND ${mediaVisibleSql('m', 'me')}
    ''', p);
    final folders = await db.query('''
      SELECT source_folder AS folder, count(*) AS n FROM media_items m
      WHERE m.household_id=@h::uuid AND m.deleted_at IS NULL AND ${mediaVisibleSql('m', 'me')}
        AND source_folder IS NOT NULL
      GROUP BY source_folder ORDER BY n DESC
    ''', p);
    return jsonOk({
      'count': asInt(total!['n']),
      'size_bytes': asInt(total['bytes']),
      'folders': folders.map((f) => {'folder': f['folder'], 'count': asInt(f['n'])}).toList(),
    });
  }

  Future<Map<String, Object?>> _visibleItem(AuthUser user, String id) async {
    final hid = await resolveHousehold(auth, user, null);
    final row = await db.queryOne('''
      SELECT m.*, u.display_name AS owner_name FROM media_items m JOIN users u ON u.id=m.owner_id
      WHERE m.id=@id::uuid AND m.household_id=@h::uuid AND m.deleted_at IS NULL
        AND ${mediaVisibleSql('m', 'me')}
    ''', {'id': id, 'h': hid, 'me': user.id});
    // Someone else's private item looks exactly like a missing one.
    if (row == null) throw ApiException.notFound('media not found');
    return row;
  }

  Future<Response> getOne(Request req, AuthUser user, String id) async =>
      jsonOk(_json(await _visibleItem(user, id)));

  /// GET /media/{id}/file — the original, with HTTP Range support.
  Future<Response> file(Request req, AuthUser user, String id) async {
    final m = await _visibleItem(user, id);
    final f = File(m['storage_path'] as String);
    if (!await f.exists()) throw ApiException.notFound('file is missing on the server');
    final total = await f.length();
    final mime = m['mime'] as String;
    final headers = {
      // Older rows may hold a type that is no longer accepted.
      'content-type': isBackupMime(mime) ? mime : 'application/octet-stream',
      'content-security-policy': "default-src 'none'; sandbox",
      'accept-ranges': 'bytes',
      'cache-control': 'private, max-age=86400',
      'content-disposition': 'inline; filename="${_safeName(m['filename'] as String)}"',
    };
    final range = req.headers['range'];
    if (range != null) {
      final r = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(range.trim());
      if (r != null && (r.group(1)!.isNotEmpty || r.group(2)!.isNotEmpty)) {
        int start, end;
        if (r.group(1)!.isEmpty) {
          start = (total - int.parse(r.group(2)!)).clamp(0, total);
          end = total - 1;
        } else {
          start = int.parse(r.group(1)!);
          end = r.group(2)!.isEmpty ? total - 1 : int.parse(r.group(2)!);
        }
        if (end >= total) end = total - 1;
        if (start > end || start >= total) {
          return Response(416, headers: {'content-range': 'bytes */$total'});
        }
        return Response(206,
            body: f.openRead(start, end + 1),
            headers: {
              ...headers,
              'content-length': '${end - start + 1}',
              'content-range': 'bytes $start-$end/$total',
            });
      }
    }
    return Response.ok(f.openRead(), headers: {...headers, 'content-length': '$total'});
  }

  /// GET /media/{id}/thumb — a 320px JPEG, generated lazily and cached.
  /// Videos have no poster yet and answer 404 (clients show a placeholder).
  Future<Response> thumb(Request req, AuthUser user, String id) async {
    final m = await _visibleItem(user, id);
    if (m['kind'] != 'photo') throw ApiException.notFound('no thumbnail');
    final cached = File('$_thumbsDir/$id.jpg');
    if (!await cached.exists()) {
      final src = File(m['storage_path'] as String);
      if (!await src.exists() || await src.length() > _maxThumbSourceBytes) {
        throw ApiException.notFound('no thumbnail');
      }
      final bytes = await src.readAsBytes();
      final out = await Isolate.run(() {
        final decoded = img.decodeImage(bytes);
        if (decoded == null) return null;
        // Never upscale: small images keep their size.
        final longest = decoded.width >= decoded.height ? decoded.width : decoded.height;
        final small = longest <= 320
            ? decoded
            : img.copyResize(decoded,
                width: decoded.width >= decoded.height ? 320 : null,
                height: decoded.height > decoded.width ? 320 : null);
        return img.encodeJpg(small, quality: 75);
      });
      if (out == null) throw ApiException.notFound('no thumbnail');
      await Directory(_thumbsDir).create(recursive: true);
      await cached.writeAsBytes(out);
    }
    return Response.ok(cached.openRead(), headers: {
      'content-type': 'image/jpeg',
      'content-length': '${await cached.length()}',
      'cache-control': 'private, max-age=86400',
    });
  }

  /// PATCH /media/{id} — owner changes visibility.
  Future<Response> patch(Request req, AuthUser user, String id) async {
    final m = await _visibleItem(user, id);
    if (m['owner_id'].toString() != user.id) {
      throw ApiException.forbidden('only the owner can change this item');
    }
    final b = await readJsonBody(req);
    final v = reqString(b, 'visibility');
    if (v != 'shared' && v != 'private') {
      throw ApiException.unprocessable('visibility must be shared or private', {'visibility': 'invalid'});
    }
    final row = await db.queryOne(
        'UPDATE media_items SET visibility=@v WHERE id=@id::uuid RETURNING *', {'v': v, 'id': id});
    return jsonOk(_json({...row!, 'owner_name': m['owner_name']}));
  }

  /// DELETE /media/{id} — owner only; hides the item (soft delete).
  Future<Response> delete(Request req, AuthUser user, String id) async {
    final m = await _visibleItem(user, id);
    if (m['owner_id'].toString() != user.id) {
      throw ApiException.forbidden('only the owner can delete this item');
    }
    await db.query('UPDATE media_items SET deleted_at=now() WHERE id=@id::uuid', {'id': id});
    return jsonOk({'ok': true});
  }

  /// POST /media/verify — which of your hashes are safely stored and readable
  /// right now. Powers
  /// "Free up space": only hashes returned here may be deleted from a phone.
  /// Only your own items count; someone else's copy proves nothing.
  Future<Response> verify(Request req, AuthUser user) async {
    final hid = await resolveHousehold(auth, user, null);
    final b = await readJsonBody(req);
    final list = b['sha256'];
    if (list is! List || list.length > 500) {
      throw ApiException.unprocessable('sha256 must be a list of at most 500 hashes', {'sha256': 'invalid'});
    }
    final hashes = <String>[];
    for (final h in list) {
      if (h is! String || !_sha256Re.hasMatch(h)) {
        throw ApiException.unprocessable('every hash must be 64 lowercase hex characters', {'sha256': 'invalid'});
      }
      hashes.add(h);
    }
    if (hashes.isEmpty) return jsonOk({'stored': <String>[]});
    final rows = await db.query('''
      SELECT sha256, storage_path, size_bytes FROM media_items
      WHERE household_id=@h::uuid AND owner_id=@u::uuid AND deleted_at IS NULL AND sha256 = ANY(@s::text[])
    ''', {'h': hid, 'u': user.id, 's': hashes});
    final stored = <String>[];
    for (final r in rows) {
      if (await readableFile(r['storage_path'] as String, asInt(r['size_bytes'])!)) {
        stored.add(r['sha256'].toString());
      }
    }
    return jsonOk({'stored': stored});
  }

  // ------------------------------------------------------------ settings

  Future<Response> getSettings(Request req, AuthUser user) async {
    final r = await db.queryOne('SELECT media_default_private FROM users WHERE id=@u::uuid', {'u': user.id});
    return jsonOk({'default_private': r?['media_default_private'] == true});
  }

  Future<Response> patchSettings(Request req, AuthUser user) async {
    final b = await readJsonBody(req);
    final v = b['default_private'];
    if (v is! bool) {
      throw ApiException.unprocessable('default_private must be true or false', {'default_private': 'invalid'});
    }
    await db.query('UPDATE users SET media_default_private=@v WHERE id=@u::uuid', {'v': v, 'u': user.id});
    return jsonOk({'default_private': v});
  }
}
