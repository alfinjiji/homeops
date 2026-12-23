# Release runbook (task: Linux installer + automated version releases)

## How releases are published (automated on merge)

Single source of truth: **`version:` in `apps/homeops/pubspec.yaml`**
(`x.y.z+build`). The mapping is mechanical:

| pubspec | git tag | Debian version |
|---|---|---|
| `0.1.0+1` | `v0.1.0` | `0.1.0-1` |

Flow (`.github/workflows/release.yml`):

1. A PR that should ship bumps `version:` in pubspec (see PR template checklist).
2. Merging to `main` triggers the release workflow. Its *detect* job compares
   the pubspec version with existing `v*` tags:
   - tag already exists → no release (idempotent re-runs are safe);
   - otherwise → release job builds (Linux bundle + APK), packages assets, and
     creates the GitHub Release with generated notes.
3. Assets on every release: `homeops_<ver>-<build>_amd64.deb`,
   `homeops_<ver>_linux-x64.tar.gz`, `homeops_<ver>_android.apk`,
   `homeops_<ver>_web.tar.gz` (served by the server, see `web-app.md`),
   `sha256sums.txt`. The workflow is also manually dispatchable from `main`
   (no-op when the current pubspec version is already tagged).

To redo a release: delete the tag + release, then re-dispatch — or just bump
the version in the next PR. Everyday PRs without a version bump publish nothing.

## Installing the Linux client (.deb)

```bash
sha256sum -c sha256sums.txt --ignore-missing   # optional integrity check
sudo apt install ./homeops_0.1.0-1_amd64.deb   # resolves Depends from your repos
homeops                                        # or launch from your app menu
```

- Installs to `/opt/homeops` with `/usr/bin/homeops` launcher, desktop entry
  and icon. Removing: `sudo apt remove homeops` (your server-side data and
  per-user app cache are untouched).
- Upgrading: install a newer `.deb` over the old one (`apt install ./…` or
  `dpkg -i`). The package is **unsigned** in 0.x: local-file installs work
  fine; GPG apt-repository signing is a follow-up once a signing key exists.
- Update flow (since 0.1.1 notify; since 0.1.3 in-app install): the app checks
  GitHub's latest release on startup **and on the login screen when logged
  out** (positive verdicts cached 12 h and re-validated against the
  running version; negative verdicts only 30 min, so a release published
  minutes after a check still surfaces promptly), and shows an
  *Update available* banner. **Update now** downloads the platform asset
  with progress, verifies it against the release's `sha256sums.txt`, then:
  Linux — installs via `pkexec apt-get install -y <deb>` (graphical sudo
  prompt) and automatically relaunches into the new version (session/token
  in the OS keyring survives); Android — hands the APK to the system
  installer (user confirms; the app cannot restart itself across an
  install). Settings → *Check for updates* forces a fresh check.
  Opt-out note: the check only talks to `api.github.com` for this repo's
  latest release and sends no identifying data beyond the standard
  GitHub request.
- Runtime deps declared in the package: `libgtk-3-0`, `libsecret-1-0`,
  `libglib2.0-0`, `libstdc++6` (what the Flutter Linux bundle links), with
  `zenity | kdialog` recommended for the file picker.

## Building packages locally

Requires Linux build deps: `clang cmake ninja-build pkg-config libgtk-3-dev g++ libsecret-1-dev`
(Debian/Ubuntu names; `libsecret-1-dev` is needed by flutter_secure_storage_linux).

```bash
infra/release/build-linux.sh dist   # dist/homeops-linux-x64.tar.gz
infra/release/build-deb.sh dist     # dist/homeops_<ver>-<build>_amd64.deb
```

Both scripts accept `BUNDLE_DIR=<existing bundle>` to package without
rebuilding (used in CI and to test packaging logic with a dummy bundle).
The `.deb` builder derives the version from pubspec unless `VERSION=` is set.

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

### CI signing (why in-app updates failed on Android)

Android installs an APK over an installed app only if both carry the same
signing certificate. The release workflow used to build with no key, so Gradle
signed with the debug key of a *fresh runner* every time: v0.7.2, v0.8.0 and
v0.8.1 each have a different certificate, so the in-app **Update** ended in
"App not installed" and only uninstall + install worked.

Fix: one permanent key, stored as GitHub Actions secrets
(`ANDROID_KEYSTORE_BASE64`, `ANDROID_KEYSTORE_PASSWORD`, `ANDROID_KEY_ALIAS`,
`ANDROID_KEY_PASSWORD`). Create them once with
`./infra/release/android-signing.sh` (needs `keytool` and `gh auth login`) and
**back up the keystore it writes**. The release job restores it into
`key.properties`, warns loudly if the secrets are missing, and prints the
certificate SHA-256 in the job summary: that value must be identical in every
release. Phones with an older build need one uninstall + install; every update
after that works in place.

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

## Server upgrades

See `docs/runbooks/backup-restore.md` (dump first, then rebuild/recreate).
Client and server versions are independent: the client talks to any
compatible API; bump only the client pubspec version to cut a client release.
