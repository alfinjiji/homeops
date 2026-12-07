# HomeOps

Self-hosted household app: manage your home server, bills (electricity, waste, internet…), reminders, notes and grocery stock — from desktop and mobile, backed by a server on your own hardware.

Full architecture, requirements and phased task plan: [`docs/plans/homeops.md`](docs/plans/homeops.md) · readable rendering: [`docs/plans/homeops-plan.html`](docs/plans/homeops-plan.html) · clickable UI prototype: [`design/homeops.html`](design/homeops.html)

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

## Develop

```bash
# shared domain package (money/recurrence) — client and server share this
cd packages/homeops_shared && dart pub get && dart test

# API (needs a Postgres; integration test expects DATABASE_URL)
cd services/api && dart pub get && dart analyze && dart test

# Flutter app
cd apps/homeops && flutter pub get && flutter analyze && flutter test
flutter run -d linux   # desktop dev; point it at your server in Settings
```

## Status

All three phases are implemented: Phase 1 bills/grocery/reminders/notes, Phase 2 Docker server panel (socket-proxy), and Phase 3 grocery batches, barcode scan, bill trends/receipts, email reminders and release packaging.

**Releases:** merging a PR to `main` that bumps `version:` in `apps/homeops/pubspec.yaml` automatically tags and publishes a GitHub Release with a Linux `.deb` installer (`sudo apt install ./homeops_<ver>-<build>_amd64.deb`), tarball and APK — see `docs/runbooks/releases.md`. See the GitHub issues on the HomeOps project board for per-task acceptance history.
