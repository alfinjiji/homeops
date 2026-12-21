# HomeOps

Self-hosted household app: manage your home server, bills (electricity, waste, internet…), reminders, notes and grocery stock — from desktop and mobile, backed by a server on your own hardware.

Full architecture, requirements and phased task plan: [`docs/plans/homeops.md`](docs/plans/homeops.md) · readable rendering: [`docs/plans/homeops-plan.html`](docs/plans/homeops-plan.html) · clickable UI prototype: [`design/homeops.html`](design/homeops.html)

**New to HomeOps?** Follow the [step-by-step setup guide](docs/setup-guide.md): server install → creating the **first admin login** → installing the app and pointing it at your server → inviting household members → password recovery.

## Stack

| Layer | Choice |
|---|---|
| Client | Flutter (Android, iOS, Windows, Linux, macOS) — one codebase in `apps/homeops` |
| API | Dart Shelf REST API in `services/api`, workers for reminders/Telegram |
| Data | PostgreSQL 16 (Docker volume), money as integer cents |
| Access | LAN/VPN only via Caddy reverse proxy — never port-forward publicly |
| Notifications | In-app inbox + on-device local notifications + Telegram bot (optional) |

## Run the server (Docker Compose)

```bash
cp infra/.env.example infra/.env   # fill secrets (openssl rand -hex 32)
cd infra && docker compose up -d --build
curl http://127.0.0.1:8080/health   # or your HTTP_PORT / Tailscale IP
```

Create the first admin via `BOOTSTRAP_ADMIN_*` in `infra/.env` (only while no users exist) or with the bundled CLI:

```bash
docker compose exec api homeops-bootstrap --email you@example.com --password '…' --timezone Asia/Kolkata --currency INR
```

Backups: see [`docs/runbooks/backup-restore.md`](docs/runbooks/backup-restore.md).

### Optional: away-from-home access, media backup, host health

Phone and desktop apps can back up photos/videos to the server (shared household gallery, per-account private items), reach the server away from home through an embedded Tailscale node, and show live server health and month-wise usage (processor, memory, temperature, network, drives, battery, power draw). See [`docs/runbooks/anywhere-access.md`](docs/runbooks/anywhere-access.md) for setup and current platform limits (`--profile anywhere`, `--profile health`).

### Optional: web app, drive health and power

`./infra/web/fetch-web.sh` installs the browser version of the app at `/app/` (add it to an iPhone Home Screen), and `sudo ./infra/host/install.sh` adds drive health, power and backup status to **Server → Health**, and fills **Server → System** and **Tasks**. See [`docs/runbooks/web-app.md`](docs/runbooks/web-app.md) and [`docs/runbooks/server-monitoring.md`](docs/runbooks/server-monitoring.md).

### Upgrading the server

```bash
git pull && cd infra && docker compose up -d --build
./web/fetch-web.sh                 # if you use the web app
sudo ./host/install.sh             # if you use the host scripts and they changed
```

Database changes apply when the API starts. Take a backup first.

### Optional: external storage

Keep photos, videos, receipts and database dumps on attached drives, combined into one pool and shown under **Server → Storage**. See [`docs/runbooks/external-storage.md`](docs/runbooks/external-storage.md). Setting it up erases the drives.

## Install the client app

Get the latest build from [GitHub Releases](https://github.com/alfinjiji/homeops/releases/latest) (or `gh release download -D /tmp/homeops-release`), verify it with the included `sha256sums.txt` (`sha256sum -c sha256sums.txt`), then install for your platform. Clients connect to your server over LAN/VPN — enter its address in the **Server URL** field on the login screen before your first login (see the [setup guide](docs/setup-guide.md)).

### Linux (.deb installer, recommended)

```bash
sudo apt install ./homeops_0.1.1-1_amd64.deb   # adjust the version to what you downloaded
homeops                                        # or launch "HomeOps" from your app menu
```

Installs to `/opt/homeops` with a launcher, desktop entry and icon. Remove with `sudo apt remove homeops`.
No apt repository backs the package yet, so there is no `apt upgrade` path — see *Updates* below.

### Linux (tarball)

```bash
tar -xzf homeops_0.1.1_linux-x64.tar.gz
./bundle/homeops
```

### Android (APK sideload)

Download `homeops_0.1.1_android.apk`, allow installs from your browser/files app, and open it.
Current builds are debug-signed until a release keystore is configured (see `docs/runbooks/releases.md`), so today's APKs upgrade in place; the first properly signed build will require uninstalling first (only local cache/settings are lost — all household data lives on the server).

### Updates

Since 0.1.1 the app checks GitHub's latest release on startup — **including on the login screen, before you log in** — and shows a banner (*“HomeOps vX.Y.Z is available”*) when one is newer than yours. Since 0.1.3 you can tap **Update now** right there: the app downloads the installer with a progress bar, verifies its checksum against the release's `sha256sums.txt`, installs it (Linux: via the standard `pkexec` password prompt; Android: via the system installer, which you confirm), and on Linux automatically restarts into the new version. Your server data, login session and settings all carry over. You can also check manually anytime under **Settings → Check for updates**, or install manually as above.

## Develop

```bash
# shared domain package (money/recurrence) — client and server share this
cd packages/homeops_shared && dart pub get && dart test

# API (needs a Postgres; integration test expects DATABASE_URL)
cd services/api && dart pub get && dart analyze && dart test

# Tunnel sidecar (Go)
cd native/homeops-net && go vet ./... && go test ./...

# Flutter app
cd apps/homeops && flutter pub get && flutter analyze && flutter test
flutter run -d linux   # desktop dev; point it at your server in Settings
```

## Status

All three phases are implemented: Phase 1 bills/grocery/reminders/notes, Phase 2 Docker server panel (socket-proxy), and Phase 3 grocery batches, barcode scan, bill trends/receipts, email reminders and release packaging.

**Releases:** merging a PR to `main` that bumps `version:` in `apps/homeops/pubspec.yaml` automatically tags and publishes a GitHub Release with a Linux `.deb` installer (`sudo apt install ./homeops_<ver>-<build>_amd64.deb`), tarball and APK — see `docs/runbooks/releases.md`. See the GitHub issues on the HomeOps project board for per-task acceptance history.
