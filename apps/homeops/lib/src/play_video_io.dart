import 'dart:io';

import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'api_client.dart';
import 'models_media.dart';

const canPlayVideo = true;

/// Copies the video to a the app's cache folder and opens it in the system's
/// player. [onProgress] returns false to stop. Returns what went wrong, or null.
Future<String?> playVideo(
  ApiClient api,
  MediaItem item,
  bool Function(int received) onProgress,
) async {
  // The app's own cache folder, not the shared /tmp.
  final dir = Directory(
    '${(await getApplicationCacheDirectory()).path}/videos',
  );
  await dir.create(recursive: true);
  final dot = item.filename.lastIndexOf('.');
  var ext = dot < 0 ? 'mp4' : item.filename.substring(dot + 1).toLowerCase();
  if (!RegExp(r'^[a-z0-9]{1,5}$').hasMatch(ext)) ext = 'mp4';
  final file = File('${dir.path}/${item.id}.$ext');

  if (!await file.exists() || await file.length() != item.sizeBytes) {
    // Keep one video at a time so the cache cannot fill the disk.
    await for (final old in dir.list()) {
      await old.delete();
    }
    final part = File('${file.path}.part');
    final sink = part.openWrite();
    var received = 0;
    var stopped = false;
    try {
      await for (final chunk in api.streamMediaFile(item.id)) {
        sink.add(chunk);
        received += chunk.length;
        if (!onProgress(received)) {
          stopped = true;
          break;
        }
        await sink.flush();
      }
    } finally {
      await sink.close();
    }
    if (stopped) {
      await part.delete();
      return null;
    }
    await part.rename(file.path);
  }
  final result = await OpenFilex.open(file.path, type: item.mime);
  return result.type == ResultType.done
      ? null
      : 'No app on this device can play this video.';
}
