import 'dart:typed_data';

import 'api_client.dart';

/// Image bytes shared by the gallery grid and the viewer, so nothing is
/// fetched twice. Thumbnails are small and kept; originals are not, so only the
/// last few stay in memory.
class MediaCache {
  final ApiClient api;
  final int maxOriginals;
  MediaCache(this.api, {this.maxOriginals = 5});

  final _thumbs = <String, Future<Uint8List>>{};
  // Insertion order doubles as least-recently-used order.
  final _originals = <String, Future<Uint8List>>{};

  Future<Uint8List> thumb(String id) =>
      _thumbs[id] ??= _fetch(_thumbs, id, thumb: true);

  Future<Uint8List> original(String id) {
    final future = _originals.remove(id) ?? _fetch(_originals, id);
    _originals[id] = future;
    while (_originals.length > maxOriginals) {
      _originals.remove(_originals.keys.first);
    }
    return future;
  }

  Future<Uint8List> _fetch(
    Map<String, Future<Uint8List>> into,
    String id, {
    bool thumb = false,
  }) {
    final future = api.getMediaBytes(id, thumb: thumb);
    // "No thumbnail" is a lasting answer; a dropped connection is not, so
    // forget it and try again next time.
    future.then<void>(
      (_) {},
      onError: (Object e) {
        if (e is! ApiException || e.status != 404) into.remove(id);
      },
    );
    return future;
  }
}
