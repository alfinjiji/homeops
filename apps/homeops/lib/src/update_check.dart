import 'dart:convert';

import 'package:http/http.dart' as http;

/// A newer GitHub release than the running build.
class UpdateInfo {
  final String latestVersion; // without leading 'v', e.g. '0.1.1'
  final String tag; // e.g. 'v0.1.1'
  final String htmlUrl;
  const UpdateInfo({
    required this.latestVersion,
    required this.tag,
    required this.htmlUrl,
  });
}

/// Compares dotted numeric versions ('0.1.0' < '0.1.1' < '0.2.0' < '1.0.0').
/// Build metadata ('+1') and any suffix after '-' are ignored; missing
/// components count as 0. Returns negative/0/positive like [Comparable].
int compareVersions(String a, String b) {
  List<int> parts(String v) {
    final core = v.trim().replaceFirst(RegExp(r'^v'), '').split('+').first.split('-').first;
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
      return UpdateInfo(latestVersion: latest, tag: tag, htmlUrl: url);
    } catch (_) {
      return null;
    }
  }
}
