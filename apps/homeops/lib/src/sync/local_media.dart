import 'dart:async';
import 'dart:io';

/// One photo or video found on this device.
class LocalMedia {
  final String path;
  final String name;
  final String mime;
  final int size;
  final DateTime takenAt;
  final String folder; // display name of the backed-up folder

  const LocalMedia({
    required this.path,
    required this.name,
    required this.mime,
    required this.size,
    required this.takenAt,
    required this.folder,
  });

  /// Identity for "already uploaded" bookkeeping. Size and time are part of
  /// it so an edited file under the same name is treated as new.
  String get key => '$path|$size|${takenAt.millisecondsSinceEpoch}';

  bool get isVideo => mime.startsWith('video/');
}

const _mimeByExt = {
  'jpg': 'image/jpeg',
  'jpeg': 'image/jpeg',
  'png': 'image/png',
  'gif': 'image/gif',
  'webp': 'image/webp',
  'heic': 'image/heic',
  'heif': 'image/heif',
  'mp4': 'video/mp4',
  'm4v': 'video/mp4',
  'mov': 'video/quicktime',
  'mkv': 'video/x-matroska',
  'webm': 'video/webm',
  '3gp': 'video/3gpp',
};

/// Mime type for a photo/video file name, or null for anything else.
String? mimeForName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  return _mimeByExt[name.substring(dot + 1).toLowerCase()];
}

abstract class LocalMediaSource {
  /// Photos and videos in [folderPath], newest first.
  Future<List<LocalMedia>> scan(String folderPath);

  /// Bytes of [m] starting at [start].
  Stream<List<int>> open(LocalMedia m, {int start = 0});

  /// Deletes [m] from the device. Returns false when it could not be removed.
  Future<bool> delete(LocalMedia m);
}

/// Reads media straight from a directory (desktop folders and, with storage
/// access, Android folders such as DCIM/Camera).
class DirectoryMediaSource implements LocalMediaSource {
  const DirectoryMediaSource();

  static String folderName(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((p) => p.isNotEmpty).toList();
    return parts.isEmpty ? path : parts.last;
  }

  @override
  Future<List<LocalMedia>> scan(String folderPath) async {
    final dir = Directory(folderPath);
    if (!await dir.exists()) return const [];
    final out = <LocalMedia>[];
    final name = folderName(folderPath);
    await for (final e in dir.list(recursive: true, followLinks: false)) {
      if (e is! File) continue;
      final base = e.uri.pathSegments.last;
      final mime = mimeForName(base);
      if (mime == null) continue;
      try {
        final stat = await e.stat();
        out.add(LocalMedia(
          path: e.path,
          name: base,
          mime: mime,
          size: stat.size,
          takenAt: stat.modified.toUtc(),
          folder: name,
        ));
      } on FileSystemException {
        // vanished while scanning
      }
    }
    out.sort((a, b) => b.takenAt.compareTo(a.takenAt));
    return out;
  }

  @override
  Stream<List<int>> open(LocalMedia m, {int start = 0}) => File(m.path).openRead(start);

  @override
  Future<bool> delete(LocalMedia m) async {
    try {
      await File(m.path).delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}
