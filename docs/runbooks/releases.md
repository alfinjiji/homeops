# Release runbook (task 3.5)

## Linux desktop (built and packaged here)

Requires Linux build deps: `clang cmake ninja-build pkg-config libgtk-3-dev g++ libsecret-1-dev`
(Debian/Ubuntu names; `libsecret-1-dev` is needed by flutter_secure_storage_linux). Then:

```bash
infra/release/build-linux.sh            # -> dist/homeops-linux-x64.tar.gz (+ .sha256)
```

The bundle in `apps/homeops/build/linux/x64/release/bundle` is self-contained
(run `./homeops` inside it). CI (`.github/workflows/ci.yml`, flutter job) runs
the same build on every PR/push and uploads the bundle as a build artifact.

## Android (APK)

Release signing is env-driven from `apps/homeops/android/key.properties`
(git-ignored; never commit it or the keystore):

```properties
storePassword=…
keyPassword=…
keyAlias=homeops
storeFile=/absolute/path/to/homeops-release.keystore
```

Create the keystore once (keep it backed up — losing it means users must
uninstall/reinstall to upgrade):

```bash
keytool -genkey -v -keystore homeops-release.keystore -alias homeops -keyalg RSA -keysize 2048 -validity 10000
flutter build apk --release
# output: apps/homeops/build/app/outputs/flutter-apk/app-release.apk
```

Without `key.properties`, release builds fall back to the debug key (CI/dev
only — such APKs cannot be upgraded in place by a properly signed later build).

## Windows / macOS

Project runners are generated (`apps/homeops/windows`, `apps/homeops/macos`);
build on a machine of that OS:

```bash
flutter build windows --release   # on Windows: produces build/windows/x64/runner/Release/
flutter build macos --release     # on macOS: produces build/macos/Build/Products/Release/
```

These were **not** compiled during development (no Windows/macOS machines in
the dev environment); treat the first build on each OS as a smoke test
(icons, window behaviour, notifications permission prompts).

## Upgrading a client

- Desktop: replace the bundle directory with the new tarball's contents
  (user data lives server-side; the local cache/token store is per-OS app data
  and survives a bundle swap in the same install location).
- Android: install the new signed APK over the old one (same signing key).
- Server: `docker compose pull/build && docker compose up -d` — see
  `docs/runbooks/backup-restore.md` for the pre-upgrade dump step.
