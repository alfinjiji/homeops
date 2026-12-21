import 'dart:async';

import 'package:crypto/crypto.dart';

import '../api_client.dart';
import '../cache_store.dart';
import 'local_media.dart';

/// What has already been backed up from this device (per account).
class SyncStore {
  final OfflineCache? _cache;
  final Map<String, String> uploaded = {}; // LocalMedia.key -> sha256
  final Map<String, String> hashes = {}; // LocalMedia.key -> sha256 (cache)
  final Map<String, String> failures = {}; // LocalMedia.key -> last error
  int mobileBytesToday = 0;
  String mobileDay = '';

  SyncStore([this._cache]);

  Future<void> load() async {
    final c = await _cache?.read('sync_state');
    final d = c?.data;
    if (d is! Map) return;
    uploaded
      ..clear()
      ..addAll((d['uploaded'] as Map? ?? const {}).map((k, v) => MapEntry('$k', '$v')));
    hashes
      ..clear()
      ..addAll((d['hashes'] as Map? ?? const {}).map((k, v) => MapEntry('$k', '$v')));
    mobileBytesToday = d['mobile_bytes'] as int? ?? 0;
    mobileDay = d['mobile_day']?.toString() ?? '';
  }

  Future<void> save() async {
    await _cache?.save('sync_state', {
      'uploaded': uploaded,
      'hashes': hashes,
      'mobile_bytes': mobileBytesToday,
      'mobile_day': mobileDay,
    });
  }

  /// Adds uploaded bytes to today's mobile-data total (resets each day).
  void addMobileBytes(int n, DateTime now) {
    final day = '${now.year}-${now.month}-${now.day}';
    if (day != mobileDay) {
      mobileDay = day;
      mobileBytesToday = 0;
    }
    mobileBytesToday += n;
  }

  int mobileBytesFor(DateTime now) =>
      mobileDay == '${now.year}-${now.month}-${now.day}' ? mobileBytesToday : 0;
}

class SyncProgress {
  final int done;
  final int total;
  final String? current;
  final double currentFraction;
  const SyncProgress(this.done, this.total, this.current, this.currentFraction);
}

class SyncSummary {
  final int uploaded;
  final int skipped; // already on the server
  final int failed;
  final bool interrupted; // network lost, cancelled, or a limit was reached
  final String? stopReason;
  const SyncSummary(this.uploaded, this.skipped, this.failed, this.interrupted, [this.stopReason]);
}

/// SHA-256 of a local file, streamed (never loads the whole file).
Future<String> hashLocal(LocalMediaSource source, LocalMedia m) async =>
    (await sha256.bind(source.open(m)).first).toString();

/// Uploads new photos/videos from the chosen folders, resumably.
///
/// Safe to stop at any time: the server keeps what it received and the next
/// run continues from the same offset.
class SyncEngine {
  final ApiClient api;
  final LocalMediaSource source;
  final SyncStore store;
  final String? deviceId;
  final String? visibility; // null = the account's default

  SyncEngine(this.api, this.source, this.store, {this.deviceId, this.visibility});

  /// Items in [folders] that are not backed up yet.
  Future<List<LocalMedia>> pending(List<String> folders) async {
    final out = <LocalMedia>[];
    for (final f in folders) {
      for (final m in await source.scan(f)) {
        if (!store.uploaded.containsKey(m.key)) out.add(m);
      }
    }
    return out;
  }

  Future<SyncSummary> run(
    List<String> folders, {
    void Function(SyncProgress)? onProgress,
    bool Function()? shouldContinue,
    void Function(int bytes)? onBytesSent,
    DateTime Function()? clock,
  }) async {
    final todo = await pending(folders);
    var uploaded = 0, skipped = 0, failed = 0, done = 0;
    bool go() => shouldContinue?.call() ?? true;
    void report(LocalMedia? m, double f) =>
        onProgress?.call(SyncProgress(done, todo.length, m?.name, f));
    report(null, 0);

    for (final m in todo) {
      if (!go()) return SyncSummary(uploaded, skipped, failed, true, 'Stopped');
      try {
        report(m, 0);
        final sha = store.hashes[m.key] ??= await hashLocal(source, m);
        final ticket = await api.startUpload(
          sha256: sha,
          sizeBytes: m.size,
          filename: m.name,
          mime: m.mime,
          takenAt: m.takenAt,
          folder: m.folder,
          visibility: visibility,
          deviceId: deviceId,
        );
        if (ticket.exists) {
          store.uploaded[m.key] = sha;
          skipped++;
        } else {
          var offset = ticket.offset;
          final uploadId = ticket.uploadId!;
          final buf = <int>[];
          var sent = offset;
          var stopped = false;
          Future<void> flush() async {
            if (buf.isEmpty) return;
            final chunk = List<int>.of(buf);
            buf.clear();
            offset = await api.appendChunk(uploadId, offset, chunk);
            onBytesSent?.call(chunk.length);
            sent = offset;
            report(m, m.size == 0 ? 1 : sent / m.size);
          }

          await for (final part in source.open(m, start: offset)) {
            buf.addAll(part);
            if (buf.length >= ticket.chunkSize) {
              await flush();
              if (!go()) {
                stopped = true;
                break;
              }
            }
          }
          if (stopped) {
            await store.save();
            return SyncSummary(uploaded, skipped, failed, true, 'Stopped');
          }
          await flush();
          await api.completeUpload(uploadId);
          store.uploaded[m.key] = sha;
          uploaded++;
        }
        store.failures.remove(m.key);
        done++;
        report(m, 1);
        await store.save();
      } on ApiNetworkException {
        await store.save();
        return SyncSummary(uploaded, skipped, failed, true, 'Connection lost');
      } on ApiException catch (e) {
        if (e.status == 401 || e.status == 403) {
          await store.save();
          return SyncSummary(uploaded, skipped, failed, true, 'Signed out');
        }
        if (e.code == 'storage_offline') {
          await store.save();
          return SyncSummary(uploaded, skipped, failed, true, 'Server storage is offline');
        }
        // The file changed or the server refused it: remember and move on.
        store.failures[m.key] = e.message;
        store.hashes.remove(m.key);
        failed++;
        done++;
      } on Object catch (e) {
        store.failures[m.key] = '$e';
        failed++;
        done++;
      }
    }
    await store.save();
    return SyncSummary(uploaded, skipped, failed, false);
  }

  /// Items that are on this device AND confirmed stored on the server for
  /// this account — the only ones "Free up space" may remove.
  Future<List<LocalMedia>> reclaimable(List<String> folders) async {
    final candidates = <LocalMedia>[];
    final shaByKey = <String, String>{};
    for (final f in folders) {
      for (final m in await source.scan(f)) {
        final sha = store.uploaded[m.key];
        if (sha != null) {
          candidates.add(m);
          shaByKey[m.key] = sha;
        }
      }
    }
    if (candidates.isEmpty) return const [];
    final verified = await api.verifyMedia(shaByKey.values.toSet().toList());
    return [for (final m in candidates) if (verified.contains(shaByKey[m.key])) m];
  }

  /// Deletes [items] from the device. Re-checks each file's hash first so a
  /// file edited since its backup is never removed.
  Future<int> freeUp(List<LocalMedia> items) async {
    var removed = 0;
    for (final m in items) {
      final recorded = store.uploaded[m.key];
      if (recorded == null) continue;
      if (await hashLocal(source, m) != recorded) continue;
      if (await source.delete(m)) {
        store.uploaded.remove(m.key);
        store.hashes.remove(m.key);
        removed++;
      }
    }
    await store.save();
    return removed;
  }
}
