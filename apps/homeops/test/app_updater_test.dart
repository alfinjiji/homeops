import 'package:flutter_test/flutter_test.dart';
import 'package:homeops/src/app_updater.dart';
import 'package:homeops/src/update_check.dart';

void main() {
  group('restartExecutableCandidates', () {
    test('strips the (deleted) suffix Linux adds after apt replaces the binary', () {
      expect(
        restartExecutableCandidates('/opt/homeops/homeops (deleted)',
            usrBinLauncherExists: false),
        ['/opt/homeops/homeops'],
      );
    });

    test('prefers the stable /usr/bin launcher when present', () {
      expect(
        restartExecutableCandidates('/opt/homeops/homeops (deleted)',
            usrBinLauncherExists: true),
        ['/usr/bin/homeops', '/opt/homeops/homeops'],
      );
    });

    test('passes a normal path through unchanged', () {
      expect(
        restartExecutableCandidates('/opt/homeops/homeops',
            usrBinLauncherExists: false),
        ['/opt/homeops/homeops'],
      );
    });
  });

  group('restartShellFallback', () {
    test('execs the installed launcher via sh -c', () {
      final (exe, args) = restartShellFallback();
      expect(exe, '/bin/sh');
      expect(args, ['-c', 'exec /usr/bin/homeops']);
    });
  });

  group('parseSha256Sums', () {
    test('parses hashes and filenames, skips junk lines', () {
      final invalid = 'a' * 63;
      final valid = 'b' * 64;
      final sums = parseSha256Sums(
          '$invalid  homeops_0.1.3-1_amd64.deb\n$valid *homeops_0.1.3_android.apk\n\ngarbage line\n');
      // 63-char hash is invalid -> skipped; 64-char hash kept, '*' stripped.
      expect(sums.containsKey('homeops_0.1.3-1_amd64.deb'), isFalse);
      expect(sums['homeops_0.1.3_android.apk'], valid);
    });
  });

  group('asset selection', () {
    const info = UpdateInfo(
      latestVersion: '0.2.0',
      tag: 'v0.2.0',
      htmlUrl: 'https://example.com/releases/v0.2.0',
      assets: [
        ReleaseAsset(
            name: 'homeops_0.2.0-1_amd64.deb',
            downloadUrl: 'https://example.com/homeops.deb',
            sizeBytes: 100),
        ReleaseAsset(
            name: 'homeops_0.2.0_android.apk',
            downloadUrl: 'https://example.com/app.apk',
            sizeBytes: 200),
        ReleaseAsset(
            name: 'sha256sums.txt',
            downloadUrl: 'https://example.com/sha256sums.txt',
            sizeBytes: 10),
      ],
    );

    test('picks the deb on Linux test hosts and finds the sums file', () {
      // flutter test runs on the host platform (Linux in local/CI).
      if (isLinuxPlatform) {
        expect(info.assetForCurrentPlatform()?.name,
            'homeops_0.2.0-1_amd64.deb');
      }
      expect(info.sha256SumsAsset?.name, 'sha256sums.txt');
    });

    test('info JSON round-trips through the throttle cache shape', () {
      final restored = UpdateInfo.fromJson(info.toJson());
      expect(restored.tag, 'v0.2.0');
      expect(restored.assets.length, 3);
      expect(restored.assets.first.name, 'homeops_0.2.0-1_amd64.deb');
    });
  });
}
