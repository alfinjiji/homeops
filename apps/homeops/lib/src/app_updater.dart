import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';

import 'update_check.dart';

class AppUpdaterException implements Exception {
  final String message;
  final String? manualCommand;
  const AppUpdaterException(this.message, {this.manualCommand});
  @override
  String toString() => message;
}

/// Parses a sha256sums.txt file into {filename: hexhash}.
Map<String, String> parseSha256Sums(String content) {
  final out = <String, String>{};
  for (final line in content.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty) continue;
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final hash = parts[0].toLowerCase();
    final name = parts[1].replaceFirst(RegExp(r'^\*'), '');
    if (RegExp(r'^[0-9a-f]{64}$').hasMatch(hash)) out[name] = hash;
  }
  return out;
}

Future<String> sha256OfFile(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}

/// Downloads, verifies and installs app updates.
///
/// Linux: download the .deb, verify it against the release's
/// sha256sums.txt, install it with `pkexec apt-get install -y`, then
/// relaunch the installed binary and exit (the session survives: tokens
/// live in the OS keyring, untouched by a deb upgrade).
/// Android: Android forbids silent installs — download + verify, then hand
/// the APK to the system installer and let the user confirm there.
class AppUpdater {
  http.Client? _activeClient;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _activeClient?.close();
    _activeClient = null;
  }

  Future<Directory> _downloadDir() async {
    final base = await getApplicationCacheDirectory();
    final dir = Directory('${base.path}/homeops_updates');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> downloadAsset(
    ReleaseAsset asset, {
    required void Function(double? fraction, int receivedBytes) onProgress,
  }) async {
    _cancelled = false;
    final dir = await _downloadDir();
    final safeName = asset.name.split(RegExp(r'[/\\]')).last;
    final file = File('${dir.path}/$safeName');
    final client = http.Client();
    _activeClient = client;
    try {
      final req = http.Request('GET', Uri.parse(asset.downloadUrl));
      final streamed = await client.send(req);
      if (streamed.statusCode < 200 || streamed.statusCode >= 300) {
        throw AppUpdaterException(
            'Download failed (HTTP ${streamed.statusCode})');
      }
      final total = streamed.contentLength ?? 0;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in streamed.stream) {
          if (_cancelled) throw const AppUpdaterException('Download cancelled');
          sink.add(chunk);
          received += chunk.length;
          onProgress(total > 0 ? received / total : null, received);
        }
      } finally {
        await sink.close();
      }
      if (_cancelled) throw const AppUpdaterException('Download cancelled');
      return file;
    } on AppUpdaterException {
      rethrow;
    } catch (e) {
      throw AppUpdaterException('Download failed: $e');
    } finally {
      client.close();
      if (identical(_activeClient, client)) _activeClient = null;
    }
  }

  /// Fetches sha256sums.txt from [sumsAssetUrl] and returns the expected
  /// hash for [filename], or null when unavailable/unlisted.
  Future<String?> expectedSha256(String sumsAssetUrl, String filename) async {
    final res = await http.get(Uri.parse(sumsAssetUrl));
    if (res.statusCode != 200) return null;
    return parseSha256Sums(res.body)[filename];
  }

  Future<void> verifySha256(File file, String expectedHex) async {
    final actual = await sha256OfFile(file);
    if (actual.toLowerCase() != expectedHex.toLowerCase()) {
      throw AppUpdaterException(
          'Checksum mismatch (expected $expectedHex, got $actual). The download may be corrupt — nothing was installed.');
    }
  }

  /// Installs [debFile] via the graphical privilege prompt (pkexec).
  /// [onLog] receives apt/dpkg output lines for the progress dialog.
  Future<void> installLinuxDeb(File debFile,
      {required void Function(String line) onLog}) async {
    final which = await Process.run('which', ['pkexec']);
    if (which.exitCode != 0) {
      throw AppUpdaterException(
        'pkexec is not available on this system, so the app cannot install updates itself.',
        manualCommand: 'sudo apt install ${debFile.path}',
      );
    }
    final process = await Process.start(
        'pkexec', ['apt-get', 'install', '-y', debFile.path]);
    final outSub = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(onLog);
    final errSub = process.stderr
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .listen(onLog);
    final code = await process.exitCode;
    await outSub.cancel();
    await errSub.cancel();
    if (code != 0) {
      throw AppUpdaterException(
        'Installation failed (exit code $code).',
        manualCommand: 'sudo apt install ${debFile.path}',
      );
    }
  }

  /// Relaunches the (newly installed) executable and exits this process.
  Future<void> restartApp() async {
    final exe = Platform.resolvedExecutable;
    await Process.start(exe, const [], mode: ProcessStartMode.detachedWithStdio);
    await Future<void>.delayed(const Duration(milliseconds: 350));
    exit(0);
  }

  /// Android: hands the APK to the system installer. Returns true when the
  /// installer was opened; the user still confirms the install there, and
  /// reopens HomeOps afterwards (Android gives apps no way to relaunch
  /// themselves across an installer session).
  Future<bool> openAndroidInstaller(File apkFile) async {
    final result = await OpenFilex.open(
      apkFile.path,
      type: 'application/vnd.android.package-archive',
    );
    return result.type == ResultType.done;
  }
}
