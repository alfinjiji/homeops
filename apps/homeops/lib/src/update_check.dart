import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'cache_store.dart';

bool get isLinuxPlatform => !kIsWeb && Platform.isLinux;
bool get isAndroidPlatform => !kIsWeb && Platform.isAndroid;

/// One downloadable file attached to a GitHub release.
class ReleaseAsset {
  final String name;
  final String downloadUrl;
  final int sizeBytes;
  const ReleaseAsset({
    required this.name,
    required this.downloadUrl,
    required this.sizeBytes,
  });

  factory ReleaseAsset.fromJson(Map<String, dynamic> j) => ReleaseAsset(
        name: j['name']?.toString() ?? '',
        downloadUrl: j['browser_download_url']?.toString() ?? '',
        sizeBytes: (j['size'] as num?)?.toInt() ?? 0,
      );
}

/// A newer GitHub release than the running build.
class UpdateInfo {
  final String latestVersion; // without leading 'v', e.g. '0.1.1'
  final String tag; // e.g. 'v0.1.1'
  final String htmlUrl;
  final String? body;
  final List<ReleaseAsset> assets;

  const UpdateInfo({
    required this.latestVersion,
    required this.tag,
    required this.htmlUrl,
    this.body,
    this.assets = const [],
  });

  /// The asset the in-app updater should download on this platform, if any:
  /// the Linux `.deb` on Linux, the `.apk` on Android. Null elsewhere.
  ReleaseAsset? assetForCurrentPlatform() {
    if (isAndroidPlatform) {
      for (final a in assets) {
        if (a.name.toLowerCase().endsWith('.apk')) return a;
      }
    } else if (isLinuxPlatform) {
      for (final a in assets) {
        if (a.name.toLowerCase().endsWith('.deb')) return a;
      }
    }
    return null;
  }

  ReleaseAsset? get sha256SumsAsset {
    for (final a in assets) {
      if (a.name == 'sha256sums.txt') return a;
    }
    return null;
  }

  Map<String, Object?> toJson() => {
        'latestVersion': latestVersion,
        'tag': tag,
        'htmlUrl': htmlUrl,
        'body': body,
        'assets': assets
            .map((a) => {
                  'name': a.name,
                  'downloadUrl': a.downloadUrl,
                  'sizeBytes': a.sizeBytes,
                })
            .toList(),
      };

  factory UpdateInfo.fromJson(Map<String, dynamic> j) => UpdateInfo(
        latestVersion: j['latestVersion'].toString(),
        tag: j['tag'].toString(),
        htmlUrl: j['htmlUrl'].toString(),
        body: j['body'] as String?,
        assets: (j['assets'] as List? ?? const [])
            .map((e) => ReleaseAsset(
                  name: (e as Map)['name'].toString(),
                  downloadUrl: e['downloadUrl'].toString(),
                  sizeBytes: (e['sizeBytes'] as num?)?.toInt() ?? 0,
                ))
            .toList(),
      );
}

/// Compares dotted numeric versions ('0.1.0' < '0.1.1' < '0.2.0' < '1.0.0').
/// Build metadata ('+1') and any suffix after '-' are ignored; missing
/// components count as 0. Returns negative/0/positive like [Comparable].
int compareVersions(String a, String b) {
  List<int> parts(String v) {
    final core =
        v.trim().replaceFirst(RegExp(r'^v'), '').split('+').first.split('-').first;
    return core.split('.').map((p) => int.tryParse(p) ?? 0).toList();
  }

  final pa = parts(a);
  final pb = parts(b);
  final len = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < len; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// Checks GitHub's latest-release endpoint for a newer HomeOps build.
/// Best-effort by design: every failure mode (offline, rate-limited,
/// malformed) returns null so startup is never blocked or errored.
class UpdateChecker {
  final http.Client _http;
  final String repo;

  UpdateChecker({http.Client? client, this.repo = 'alfinjiji/homeops'})
      : _http = client ?? http.Client();

  Future<UpdateInfo?> checkLatest(String currentVersion) async {
    try {
      final res = await _http.get(
        Uri.https('api.github.com', '/repos/$repo/releases/latest'),
        headers: {
          'Accept': 'application/vnd.github+json',
          'User-Agent': 'HomeOps',
        },
      );
      if (res.statusCode != 200) return null;
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      final tag = j['tag_name']?.toString() ?? '';
      final url = j['html_url']?.toString() ?? '';
      if (tag.isEmpty || url.isEmpty) return null;
      final latest = tag.replaceFirst(RegExp(r'^v'), '');
      if (compareVersions(latest, currentVersion) <= 0) return null;
      return UpdateInfo(
        latestVersion: latest,
        tag: tag,
        htmlUrl: url,
        body: j['body'] as String?,
        assets: (j['assets'] as List? ?? const [])
            .map((e) => ReleaseAsset.fromJson((e as Map).cast<String, dynamic>()))
            .toList(),
      );
    } catch (_) {
      return null;
    }
  }
}

/// Startup/login-screen check, throttled via the offline cache
/// ('update_check' key) to protect GitHub API quota:
///
/// - Positive verdicts ("vX is available") are reused for up to 12h, but
///   only if X is *still newer than the running version* — a cache entry
///   in favour of a version you've since installed is ignored.
/// - Negative verdicts ("nothing newer") are cached for only 30 minutes.
///   Caching a null for 12h (the original behaviour) meant a check made
///   minutes before a release published suppressed the banner for half a
///   day — the bug this replaces.
/// Manual checks pass `force: true`.
Future<UpdateInfo?> checkForUpdateThrottled(
  String currentVersion, {
  OfflineCache? cache,
  bool force = false,
  UpdateChecker? checker,
}) async {
  const positiveMaxAge = Duration(hours: 12);
  const negativeMaxAge = Duration(minutes: 30);
  if (cache != null && !force) {
    final cached = await cache.read('update_check');
    final data = cached?.data;
    if (cached != null && data is Map) {
      final age = DateTime.now().toUtc().difference(cached.fetchedAt.toUtc());
      final infoJson = data['info'];
      if (infoJson is Map) {
        final info = UpdateInfo.fromJson(infoJson.cast<String, dynamic>());
        if (compareVersions(info.latestVersion, currentVersion) > 0 &&
            age < positiveMaxAge) {
          return info;
        }
        // Stale or already-installed version: fall through to a fresh check.
      } else if (age < negativeMaxAge) {
        return null;
      }
    }
  }
  final info = await (checker ?? UpdateChecker()).checkLatest(currentVersion);
  await cache?.save('update_check', {'info': info?.toJson()});
  return info;
}
