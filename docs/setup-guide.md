# HomeOps setup guide — step by step

From a bare machine to a logged-in household. Allow ~20 minutes for the server
and first login; inviting family members takes a minute each after that.

**There are no default credentials.** You create the first admin yourself
(step 3), its password exists only as a one-way hash in the database, and
everyone else joins by invite (step 6). Keep the server operator secrets
(step 2) separate from user passwords: they unlock different things.

```
┌─────────────────────────────┐        LAN / VPN (Tailscale/WireGuard)
│  Home server (Docker)       │◄──────────────────────────────────┐
│  Caddy :8080 → API → Postgres│                                   │
│  docker-socket-proxy (panel) │        Phone / desktop apps       │
└─────────────────────────────┘        (server URL set at login) ──┘
```

## 1. Prerequisites

- A host that stays on: any Linux machine with **Docker Engine + Compose v2**
  (`docker compose version` works), `git`, and `openssl`.
- A free TCP port on that host (default `8080`) reachable from your devices.
- Optional but recommended for phone access away from home: **Tailscale**
  (or WireGuard) installed on the server and on each phone. HomeOps itself
  contains no VPN — it just needs your devices to reach the server's address.

## 2. Set up the server

```bash
git clone https://github.com/alfinjiji/homeops.git
cd homeops/infra
cp .env.example .env
chmod 600 .env
```

Edit `.env` in an editor (don't echo secrets into shell history). Fill in:

| Variable | What to put |
|---|---|
| `POSTGRES_PASSWORD` | `openssl rand -hex 24` — database password |
| `JWT_SECRET` | `openssl rand -hex 32` — token signing secret (≥16 chars) |
| `HTTP_PORT` | Free port on the host, default `8080`. If that port is already taken (e.g. Apache), pick another such as `18080` and use the same port in the app's Server URL |
| `HOST_BIND` | `0.0.0.0` for LAN, or your Tailscale IP (`100.x.y.z`) to bind VPN-only |
| `HOMEOPS_TIMEZONE` | e.g. `Asia/Kolkata` |
| `HOMEOPS_CURRENCY` | e.g. `INR` |
| `BOOTSTRAP_ADMIN_EMAIL` / `_PASSWORD` / `_NAME` | **Your first admin login** (step 3, option A). Password ≥ 8 chars; use a unique passphrase |
| `TELEGRAM_BOT_TOKEN` | Leave empty for now (step 7) |
| `DOCKER_ALLOW_LIST` | Leave empty for now (read-only server panel; step 7) |

⚠️ Never port-forward this port to the public internet. Reach it over LAN/VPN only.

Start the stack and check it:

```bash
docker compose up -d --build
docker compose ps                 # db + api healthy, caddy up
curl http://127.0.0.1:8080/health # {"status":"ok","db":"up","version":"0.1.x"}  (use your HTTP_PORT)
```

If the API logs errors, `docker compose logs api db` shows why (usually a
missing/wrong secret in `.env`).

### Using this same machine as the server (all-in-one desk setup)

Yes — the recommended simple setup is: **this PC runs both the Docker stack
(step 2) and the app**. Nothing extra to install; the `db`, `api`, `caddy`
and `docker-proxy` services have `restart: unless-stopped`, so the stack
comes back after reboots/power cuts as long as Docker itself starts on boot
and the PC stays awake (disable sleep/suspend on a laptop used this way).

- **On this PC:** set the app's Server URL to `http://127.0.0.1:<HTTP_PORT>`
  (your `.env` port — not necessarily 8080 if something else uses it).
- **Other devices at home:** use the PC's LAN address instead, e.g.
  `http://192.168.1.50:<HTTP_PORT>` (find it with `hostname -I` on the PC;
  consider reserving that IP in your router so it doesn't change).
  If a firewall is enabled, allow the port from your home LAN only, e.g.
  `sudo ufw allow from 192.168.0.0/16 to any port <HTTP_PORT> proto tcp`.
- **Away from home:** add Tailscale on this PC and your phone (step 4 table)
  and use the `100.x.y.z` address / MagicDNS name instead of the LAN IP.

Then create the first admin (step 3) and log in from here and/or there.

## 3. Create the first admin account (your login)

Pick **one** option:

**Option A — env bootstrap (set in step 2, before first `up`).**
If `BOOTSTRAP_ADMIN_EMAIL`/`_PASSWORD` were filled in *before* the stack
first started, the admin was created automatically. Nothing else to do —
log in with those credentials in step 5.

**Option B — CLI bootstrap (any time before any user exists).**

```bash
cd infra
docker compose exec api homeops-bootstrap \
  --email you@example.com \
  --password 'a-unique-passphrase' \
  --name 'Your Name' \
  --timezone Asia/Kolkata \
  --currency INR
# → "bootstrap admin created"
```

Notes:

- This works **only while zero users exist**. Afterwards it reports
  `users already exist` and changes nothing — that is intentional.
- Choose the email carefully: there is no "change email" UI. (Password *can*
  be reset by the operator — step 9.)
- Only the hash of the password is stored (PBKDF2); nobody can read it back.

## 4. Install the app and tell it where the server is

Install a client build per [README → Install the client app](../README.md#install-the-client-app)
(Linux `.deb`, tarball, or Android APK from
[GitHub Releases](https://github.com/alfinjiji/homeops/releases/latest)).

Open HomeOps. On the **login screen**, set **HomeOps server URL** and tap
**Save & reconnect** — you must do this *before* your first login on a new
device:

| Device location | Server URL example |
|---|---|
| Same machine as the server | `http://127.0.0.1:8080` (default; use your `HTTP_PORT`) |
| Home Wi-Fi (phone/other PC) | `http://192.168.1.50:8080` (server's LAN IP: `hostname -I` on the server) |
| Away from home (Tailscale) | `http://100.x.y.z:8080` or `http://homeops.<tailnet>.ts.net:8080` |

Sanity check from the device's browser first: opening
`http://<that-address>/health` should show `{"status":"ok",…}`.
If it doesn't, fix reachability (same Wi-Fi/VPN, port, firewall) before
debugging credentials.

## 5. Log in (first admin)

On the **Log in** tab: the email + password from step 3
(email is case-insensitive; passwords are case-sensitive).

- ✅ Logged in → you land on the dashboard. Sessions last ~15 min per API
  call, refreshed transparently by a 30-day rotating refresh token stored in
  the device's secure storage — you normally stay logged in.
- ❌ `invalid credentials` → wrong email/password, or the bootstrap in step 3
  never ran (server has no users). Re-check step 3, or reset in step 9.
- ❌ Network errors → the server URL (step 4) is wrong/unreachable.

## 6. Invite your household

Only an **admin** can invite: **Settings → Invite member** → enter the
person's email and role (**Member** normally; **Admin** only if they should
manage members, delete bills, or restart server containers) → **Create invite**.

Share the code it shows **privately** (in person/secure chat — codes are
bearer credentials). It expires in **48 hours** and works once.

The invited person, on their device:

1. Installs the app and sets the server URL (step 4).
2. Opens the **Accept invite** tab on the login screen.
3. Enters the code, their display name, and chooses their own password (≥ 8 chars).
4. Taps **Join household** → logged in immediately.

Repeat per person. Members and admins share the same household data
(bills, grocery, notes, reminders); admins additionally manage members,
household settings, bill deletion, and server-panel actions.

## 7. Optional configuration

- **After the first login:** delete `BOOTSTRAP_ADMIN_PASSWORD` from
  `infra/.env` (it is only used while no users exist), and keep the file
  private with `chmod 600 infra/.env`.
- **Web app, drive health and power:** see
  [web-app.md](runbooks/web-app.md).
- **Telegram reminders:** create a bot via Telegram's @BotFather, put its
  token in `TELEGRAM_BOT_TOKEN` in `infra/.env`, recreate the API
  (`docker compose up -d api`). Then each user: **Settings → Telegram → Link**,
  and sends the 6-digit code (`/link 123456`, valid 10 min) to the bot.
- **Server-panel actions:** set `DOCKER_ALLOW_LIST` in `.env`
  (e.g. `jellyfin,nextcloud` or `infra/api` — compose project/service names),
  recreate the API. Empty = read-only snapshots only.
- **Timezone/currency:** Settings → Household (admin). Bills due dates follow
  the household timezone.
- **Backups:** schedule the nightly dump from
  [backup-restore.md](runbooks/backup-restore.md) (cron example included).
- **Phone notifications:** allow notifications when Android/iOS asks; local
  reminders are scheduled from synced data and also work offline.

## 8. Credential reference

| Credential | Created where | Stored as | If lost |
|---|---|---|---|
| Admin/member passwords | Step 3 / invite accept (step 6) | PBKDF2 hashes in Postgres | Operator reset (step 9) |
| Invite codes | Settings → Invite member | SHA-256 hash, 48 h expiry | Admin issues a new code |
| Session tokens | Login / refresh rotation | Device secure storage + hash in DB | Log in again; logout revokes |
| `POSTGRES_PASSWORD`, `JWT_SECRET`, bot token | `infra/.env` (mode 600) | Plaintext in that file only | DB pw: reset in Postgres + `.env`; JWT: rotating it forces re-login only |

## 9. Forgot password — operator reset

There is deliberately **no in-app reset flow** (no email server to trust).
Anyone with shell access to the server (the operator) resets it:

```bash
cd infra
docker compose exec api homeops-reset-password \
  --email you@example.com --password 'a-new-unique-passphrase'
# → "password reset for you@example.com (all sessions revoked)"
```

The user then logs in with the new password on all devices (old sessions are
revoked). Admins cannot reset other people's passwords from the app.

## 10. Updating

- **Apps:** since 0.1.1 the app banner/Settings check notifies you about new
  GitHub releases; install the new `.deb`/APK over the old (see README).
- **Server:** take a backup dump, `git pull`, `docker compose up -d --build`
  (details in [backup-restore.md](runbooks/backup-restore.md)).

## 11. Troubleshooting

| Symptom | Check |
|---|---|
| `/health` unreachable from phone | Server URL port/IP, same Wi-Fi or VPN connected, `docker compose ps` healthy, no port-forward needed |
| Test connection: “Something else is answering on this port” | Another service owns that port (e.g. Apache on 8080 — check with `ss -ltn`), or the app port ≠ server `HTTP_PORT`. Align them: either free the port or set `HTTP_PORT` in `infra/.env` to a free port, `docker compose up -d`, and enter that port in the app |
| `invalid credentials` at login | Bootstrap ran? (step 3) Email typo? Reset via step 9 |
| Invite says expired/invalid | Codes live 48 h and work once — admin generates a new one (step 6) |
| App keeps asking to log in | Device clock skew, or another device reused an old refresh token (revokes that session family — log in again) |
| Server panel shows stale data | `docker compose logs api docker-proxy`; ensure the `docker-proxy` service is up |
| Telegram code rejected | Codes expire in 10 min — generate a fresh one in Settings |
