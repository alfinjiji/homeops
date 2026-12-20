# HomeOps — Anywhere access, media sync & host health — Implementation Plan

Extends [`homeops.md`](homeops.md) (Phases 1–3). Design prototype: the "HomeOps — Anywhere access, Media sync & Server health" canvas (mobile + desktop). Numbering continues as Phases 4–6.

## 1. Summary

Three additions, in this order of risk:

1. **Anywhere access (Phase 4)** — an embedded Tailscale node (`tsnet`) inside the app, so a phone or desktop reaches the home server from any network without the Tailscale app or a system VPN. The app prefers the LAN and falls back to the tunnel.
2. **Media backup + gallery (Phase 5)** — chosen phone folders upload to a shared household library. Auto-sync on home network, optional sync over the internet, gallery with sync-state badges, per-item/per-user *private* visibility, opt-in "free up space".
3. **Host health & usage (Phase 6)** — CPU, memory, temperature, load, battery health, disks, plus monthly *real* kWh (smart plug), internet GB, storage GB, bills, and user-defined metrics, with customizable cycle/history/alerts.

## 2. Decisions (confirmed)

| Topic | Decision |
|---|---|
| First platforms | Android + desktop (Windows/Linux/macOS). iOS later, after a spike. |
| Server hardware | Old laptop with battery → battery health is first-class. |
| Pairing | One tailnet; admin shows a QR with a single-use pre-auth key; each member's app joins as its own device. |
| Electricity | **Real kWh** from a smart plug (Shelly / Tasmota) on the server's power line. Not estimated. |
| Media library | **Shared** household library. Each account may mark items (or set a default) **private** → only that user can list/see/fetch them. |
| Free up space | **Off by default.** User can enable it, and can manually clear already-backed-up media from the phone. Never automatic deletion. |
| Metrics | Electricity kWh, internet GB, storage GB, existing bills ₹, and **user-added custom metrics** (e.g. water, gas) entered manually. |
| Internet sync | Optional, off by default; Wi-Fi-only vs +mobile-data, only-while-charging, daily mobile cap. |

## 3. Requirements

### Functional
- F1 Pair a device once via QR; afterwards no manual VPN/Tailscale interaction.
- F2 Route selection: LAN when the server is directly reachable, else tunnel. Visible but non-interactive status chip.
- F3 Device revocation (admin removes a device → node deleted, sessions revoked).
- F4 Select phone folders to back up; per-folder on/off; resumable, deduplicated uploads.
- F5 Auto-sync when on home network; optional sync over the internet.
- F6 Gallery: timeline by day, folder filter, search by date/folder, detail panel, sync-state badge (backed up / waiting / server only).
- F7 Visibility: shared (default) or private per item; per-user default setting; private items invisible to every other account **including admins**.
- F8 Opt-in "Free up space": delete from the phone only items the server has verified by hash; always confirmed by the OS prompt.
- F9 Host health: CPU, memory, load, temperature, disks, battery (health %, cycles, capacity Wh, charge, power draw).
- F10 Usage by month with projection: kWh (plug), internet GB, storage GB, bills; custom metrics; configurable billing-cycle day, 6/12-month history, alert threshold.

### Non-functional
- Nothing exposed to the public internet; tunnel ACLs restrict clients to the HomeOps service only.
- Upload survives app kill, network switch (Wi-Fi ↔ mobile), and server restart without re-sending finished chunks.
- Gallery scrolls smoothly at 50k items (paged API + cached thumbnails).
- Battery cost on phone: no continuous background service; sync runs as constrained periodic/triggered work.
- Originals are stored byte-identical (no re-encode).

### Out of scope (this plan)
iOS background sync, face/object search, albums/sharing links outside the household, video transcoding for streaming, Headscale (kept as a documented alternative).

## 4. Architecture

```
Phone / Desktop app (Flutter)
  ├─ Dart HTTP client ── http://127.0.0.1:<port>  (loopback only)
  │        ▲
  ├─ NetBridge (Go, tsnet)  ── WireGuard (userspace) ──┐
  │     Android: gomobile AAR via platform channel     │   Tailnet
  │     Desktop: bundled sidecar `homeops-net`         │
  └─ LAN probe: GET <lan-url>/health + cert pin ───────┼─► Caddy ► API
                                                       │
Home server (laptop)                                   │
  ├─ tailscale (official container, tag:homeops-server)◄┘  serves 443 → Caddy
  ├─ api (Dart Shelf)  — existing + media + usage modules
  ├─ db (Postgres 16)
  ├─ media-worker — thumbnails (libvips/ffmpeg), hash verify, cleanup
  ├─ homeops-agent (host pid/proc access) — pushes host samples
  └─ plug poller (Shelly/Tasmota, inside api) — pulls energy counter
```

**Route selection (client):** on app start, network change and before each sync run: probe the stored LAN URL with a short timeout (~800 ms) and verify the server certificate/key fingerprint stored at pairing; success → use LAN. Otherwise start/keep the embedded tailnet node and use the tunnel. Do **not** rely on Wi-Fi SSID (needs location permission, spoofable); "home network" = "server reachable on LAN and fingerprint matches". Optionally show the SSID as a hint only.

**Why a loopback proxy:** the Dart stack keeps standard `dio`/TLS code. The Go bridge exposes `127.0.0.1:<random port>`, forwarding to `homelab-01:443` over the tailnet. Bind to loopback only and require a per-launch random token header so other local apps cannot use the tunnel.

**Tailnet policy (ACL):**
- `tag:homeops-client` → may reach only `tag:homeops-server:443`.
- Clients cannot reach each other or anything else.
- Pairing keys: single-use, pre-authorized, ≤10 min expiry, tagged `tag:homeops-client`, created by the API using a Tailscale OAuth client (scope: auth keys + devices, stored in `infra/.env`, never in the app).
- Revocation: `DELETE /devices/{id}` calls Tailscale device delete + revokes the HomeOps session family.

**Pairing QR payload (JSON, base64):** `{v, serverName, lanUrl, tailnetHost, preauthKey, certFingerprint, pairingCode}`. The pre-auth key joins the node; the `pairingCode` is then exchanged over the new channel for a HomeOps device token (so a leaked QR image is useless after first use/expiry).

## 5. Data / DB design (migration `003_anywhere_media_usage.sql`)

```sql
-- devices (paired app installs)
CREATE TABLE devices (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  name text NOT NULL,                  -- "Pixel 8"
  platform text NOT NULL,              -- android|windows|linux|macos|ios
  tailnet_node_id text NULL,
  last_seen_at timestamptz NULL,
  revoked_at timestamptz NULL,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE pairing_codes (
  code_hash text PRIMARY KEY,
  created_by uuid NOT NULL REFERENCES users(id),
  expires_at timestamptz NOT NULL,
  used_at timestamptz NULL
);

-- media
CREATE TABLE media_items (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id),
  owner_id uuid NOT NULL REFERENCES users(id),
  device_id uuid NULL REFERENCES devices(id),
  sha256 bytea NOT NULL,
  filename text NOT NULL,
  mime text NOT NULL,
  kind text NOT NULL CHECK (kind IN ('photo','video')),
  size_bytes bigint NOT NULL,
  taken_at timestamptz NOT NULL,
  width int NULL, height int NULL, duration_ms int NULL,
  source_folder text NULL,             -- "Camera"
  visibility text NOT NULL DEFAULT 'shared' CHECK (visibility IN ('shared','private')),
  storage_path text NOT NULL,
  thumb_path text NULL,
  created_at timestamptz NOT NULL DEFAULT now(),
  deleted_at timestamptz NULL,
  UNIQUE (household_id, owner_id, sha256)   -- dedupe per owner
);
CREATE INDEX idx_media_timeline ON media_items(household_id, taken_at DESC) WHERE deleted_at IS NULL;
CREATE TABLE media_uploads (            -- resumable upload sessions
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  owner_id uuid NOT NULL REFERENCES users(id),
  sha256 bytea NOT NULL, size_bytes bigint NOT NULL,
  received_bytes bigint NOT NULL DEFAULT 0,
  meta jsonb NOT NULL, temp_path text NOT NULL,
  expires_at timestamptz NOT NULL, created_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE sync_folders (             -- per device folder selection (server copy for multi-device view)
  device_id uuid REFERENCES devices(id) ON DELETE CASCADE,
  folder text NOT NULL, enabled boolean NOT NULL DEFAULT true,
  PRIMARY KEY (device_id, folder)
);
ALTER TABLE users ADD COLUMN media_default_private boolean NOT NULL DEFAULT false;

-- host health + usage
CREATE TABLE host_samples (             -- 1-min raw (keep 7 d) + hourly rollup (keep 2 y)
  host_id uuid REFERENCES server_hosts(id) ON DELETE CASCADE,
  ts timestamptz NOT NULL, resolution text NOT NULL,  -- 'raw'|'hour'
  cpu_pct real, mem_used bigint, mem_total bigint, load1 real, load5 real, load15 real,
  temp_c real, battery jsonb NULL,       -- {capacity_pct,status,energy_full_wh,energy_design_wh,cycles,power_w}
  disks jsonb NULL,                      -- [{mount,used,total}]
  PRIMARY KEY (host_id, resolution, ts)
);
CREATE TABLE usage_metrics (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  household_id uuid NOT NULL REFERENCES households(id),
  key text NOT NULL, name text NOT NULL, unit text NOT NULL,
  source text NOT NULL CHECK (source IN ('plug','net_counters','storage','bills','manual')),
  config jsonb NOT NULL DEFAULT '{}',    -- plug: {kind:'shelly'|'tasmota', url}; bills: {category_id}
  cycle_day int NOT NULL DEFAULT 1 CHECK (cycle_day BETWEEN 1 AND 28),
  history_months int NOT NULL DEFAULT 6 CHECK (history_months IN (6,12)),
  alert_threshold numeric NULL, sort int NOT NULL DEFAULT 0,
  UNIQUE (household_id, key)
);
CREATE TABLE usage_readings (           -- per cycle, derived or manual
  metric_id uuid REFERENCES usage_metrics(id) ON DELETE CASCADE,
  period_start date NOT NULL, value numeric NOT NULL, estimated boolean NOT NULL DEFAULT false,
  PRIMARY KEY (metric_id, period_start)
);
CREATE TABLE usage_counters (           -- cumulative counters (plug Wh, net bytes) for delta math
  metric_id uuid REFERENCES usage_metrics(id) ON DELETE CASCADE,
  ts timestamptz NOT NULL, counter numeric NOT NULL,
  PRIMARY KEY (metric_id, ts)
);
```

Notes: cumulative counters tolerate reboot/reset (a decrease starts a new baseline; never negative). Per-cycle value = sum of positive deltas between `period_start` and next boundary. Bills source reads `bill_occurrences` (no copy). Storage = growth of the media + DB volume per cycle.

## 6. API / interfaces

All under the existing auth; mutating endpoints write `audit_events`.

| Method | Path | Notes |
|---|---|---|
| POST | `/devices/pairing` (admin) | Creates pairing code + Tailscale pre-auth key, returns QR payload |
| POST | `/devices/pair` | `pairingCode` + device info → device token (once) |
| GET/DELETE | `/devices`, `/devices/{id}` | List; revoke (admin or owner) |
| POST | `/media/uploads` | `{sha256,size,filename,mime,takenAt,folder,visibility?}` → `{status:'exists',id}` or `{uploadId,offset:0,chunkSize}` |
| PATCH | `/media/uploads/{id}` | `Upload-Offset` header + chunk; returns new offset; idempotent on repeat |
| POST | `/media/uploads/{id}/complete` | Verifies size + SHA-256, moves file, enqueues thumbnail |
| GET | `/media?cursor&folder&from&to&owner` | Keyset paging; **filters out other users' `private` rows in SQL** |
| GET | `/media/{id}/thumb`, `/media/{id}/file` | Range-capable; same visibility check |
| PATCH | `/media/{id}` | `visibility` (owner only) |
| POST | `/media/verify` | `{sha256[]}` → which are safely stored (for Free up space) |
| GET | `/server/health` | Latest sample + 24 h series |
| GET | `/usage/metrics` , `/usage/metrics/{id}/series?months=` | Series + projection + alert state |
| POST/PATCH/DELETE | `/usage/metrics` | Create custom metric, change cycle/history/threshold |
| POST | `/usage/metrics/{id}/readings` | Manual entry (custom metrics) |
| POST | `/agent/samples` (agent token) | Host agent push; token via env, not user auth |

Visibility rule (single source of truth): `visibility='shared' OR owner_id = :me`. Implemented once in a query helper and covered by tests for every media endpoint (list, thumb, file, verify, search, counts).

## 7. Client design notes (Flutter)

- `NetBridge` interface: `start(authKey)`, `status()`, `localProxyUrl`, `stop()`. Implementations: Android (platform channel → AAR), desktop (spawn sidecar, JSON over stdio), stub for tests.
- `RouteResolver` picks LAN vs tunnel; exposes a stream for the status chip. API client base URL comes from it.
- Sync engine: `photo_manager` to read MediaStore; local SQLite table `local_media(path, sha256, state)`; hashing off the UI isolate; `workmanager` periodic + connectivity-triggered work with constraints (unmetered / charging as configured). The tunnel starts inside the work item, and shuts down after.
- Free up space: lists only items the server confirmed via `/media/verify`; Android 11+ `MediaStore.createDeleteRequest` shows the system confirmation. Disabled until the user enables it in Sync settings.
- Gallery: `SliverGrid` + keyset paging, thumbnail disk cache, status badge from `local_media` ∪ server list. Private items show a lock badge.
- Server screen: Health / Usage segmented views as in the prototype; chart is custom-painted (no heavy dependency); customization persisted server-side per metric.

## 8. Implementation plan

Sizes: S ≤½ day, M ≈1 day, L = split first. Each phase starts only after the previous one passes acceptance on the real host.

### Phase 4 — Anywhere access (embedded Tailscale)
| # | Task | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|
| 4.0 | **Spike (go/no-go):** `tsnet` → `gomobile` AAR, call from a Flutter test app on a real Android phone, reach `homelab-01:443` on mobile data with the Tailscale app uninstalled | — | HTTP `/health` 200 over mobile data; no VPN icon; APK size delta and idle battery noted. **If it fails, fall back to requiring the system Tailscale app and drop 4.3–4.5.** | M |
| 4.1 | Server tailnet node: official `tailscale` container (tag `homeops-server`), serve 443→Caddy; ACL file + README; `.env` OAuth client | 4.0 | Server reachable by tailnet name; ACL test: client tag cannot reach any other port/node | M |
| 4.2 | DB migration (devices, pairing_codes); `POST /devices/pairing`, `/devices/pair`, list/revoke; Tailscale API client with fake in tests | 4.1 | Single-use + expiry enforced; revoke deletes node + sessions; negative tests | M |
| 4.3 | Go bridge module: start/stop/status, loopback proxy with per-launch token; Android AAR build in CI (cache NDK) | 4.0 | Instrumented smoke test passes; AAR built in CI under the existing 8-min budget | L→split 4.3a bridge, 4.3b CI |
| 4.4 | Flutter `NetBridge` + `RouteResolver` (LAN probe + fingerprint, tunnel fallback, status chip) | 4.2, 4.3 | Switching Wi-Fi→mobile data swaps route within ~5 s without logging out; chip reflects state | M |
| 4.5 | Pair screen (QR scan), admin "Add device" + Devices list in Settings | 4.4 | Pair a second phone from desktop QR end to end | M |
| 4.6 | Desktop sidecar `homeops-net` for Windows/Linux/macOS, packaged in installers/.deb | 4.3 | Desktop works on a different network with no Tailscale installed | M |

### Phase 5 — Media sync & gallery
| # | Task | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|
| 5.1 | Migration (media tables) + storage layout + visibility query helper | 4.2 | Helper unit-tested; private rows never returned for other users, admin included | M |
| 5.2 | Resumable upload API (create/patch/complete, dedupe, hash verify, cleanup of expired uploads) | 5.1 | Kill mid-upload → resume from offset; duplicate sha → `exists`; corrupt chunk rejected | M |
| 5.3 | Media worker: thumbnails (photo + video poster), dimensions/duration, EXIF `taken_at` | 5.2 | 10k-item fixture processed; originals byte-identical | M |
| 5.4 | List/thumb/file endpoints with keyset paging, Range support, visibility filtering, `PATCH visibility`, `/media/verify` | 5.1 | Auth-matrix tests for every endpoint (owner / other member / admin) | M |
| 5.5 | Client sync engine: folder picker, MediaStore scan, hash, queue, upload, retry/backoff; WorkManager constraints | 4.4, 5.2 | 500-photo batch completes on LAN; app kill + reboot resumes; no duplicates on server | L→split scan/hash, upload, scheduling |
| 5.6 | Sync screen: progress, home-Wi-Fi switch, internet switch + sub-options (Wi-Fi/mobile, charging, daily cap), folder toggles | 5.5 | Settings change behavior without restart; mobile cap enforced | M |
| 5.7 | Gallery (mobile + desktop): grid, day groups, folder chips, detail panel, status badges, private toggle/default | 5.4 | 50k-item list scrolls without jank; private toggle hides item for other account immediately | L→split mobile, desktop |
| 5.8 | Free up space (opt-in, default off): verify → OS delete request; manual "Clear backed-up media" | 5.5, 5.4 | Never offers an unverified item; disabled by default; cancel in OS dialog leaves everything intact | M |
| 5.9 | Backup/restore runbook update: media volume, restore drill with 1 GB sample | 5.2 | Drill reproduces library + visibility flags | S |

### Phase 6 — Host health & usage
| # | Task | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|
| 6.1 | `homeops-agent`: reads `/proc`, hwmon/thermal, `/sys/class/power_supply/BAT*`, disks, net counters; pushes every 60 s; Compose service with read-only mounts | 2.1 | Values match `top`/`sensors`/`upower` within tolerance on the laptop; agent down → host marked stale | M |
| 6.2 | Migration + `/agent/samples`, `/server/health`, rollup job (raw 7 d → hourly 2 y) | 6.1 | Retention job tested; API returns latest + 24 h series | M |
| 6.3 | Smart-plug adapters (Shelly Gen2 RPC `Switch.GetStatus` → `aenergy.total`; Tasmota `Status 8` → `ENERGY.Total`) polled every 60 s into `usage_counters` | 6.2 | Fake-device tests incl. counter reset and device offline gap (gap marked, never negative) | M |
| 6.4 | Usage engine: cycle boundaries, projection, thresholds, bills source, net/storage sources, custom metrics + manual readings | 6.3 | Golden tests across cycle_day 1/5, 28-day month, DST; projection matches hand calc | M |
| 6.5 | Alerts: battery health < 70 %, temp > 75 °C sustained, projected over threshold → existing `kind=server` reminders (dedupe + cooldown) | 6.4 | Single alert per breach; recovery clears | S |
| 6.6 | Flutter Server Health view (cards, battery, disks) | 6.2 | Matches prototype; stale state shown when agent down | M |
| 6.7 | Flutter Usage view: metric tabs, chart with projection, customize panel (cycle day, history, threshold), Add metric, manual entry | 6.4 | Changes persist per household; custom "Water" metric end to end | M |
| 6.8 | Desktop Server page (health + usage with inline customization) | 6.6, 6.7 | Parity with mobile; responsive down to narrow windows | M |

## 9. Testing strategy
- **Visibility matrix**: automated tests for owner / other member / admin on every media endpoint (the highest-impact security property).
- **Upload**: property-style tests for chunk ordering/duplication, resume after server restart, hash mismatch.
- **Usage math**: golden fixtures for counter resets, cycle boundaries, projection.
- **Network**: `NetBridge` and `RouteResolver` unit-tested with fakes; real-device checklist for LAN↔mobile switches (manual, release gate).
- **Android CI**: bridge AAR build + smoke; keep the existing time budget with caching.

## 10. Security, performance & ops
- Tunnel ACL limits clients to one port on one tag; per-device revocation; pairing keys single-use ≤10 min; Tailscale OAuth secret only on the server.
- Loopback proxy token prevents other local apps from riding the tunnel.
- Private media: enforced in SQL, not in the UI. Honest limit: the server owner can still read files on disk — optional later enhancement is per-user encrypted storage.
- Cert pinning to the fingerprint captured at pairing; LAN probe must match it.
- Storage: media on a dedicated volume with disk-usage alert (reuse 2.5 alert); backups include it (size note in runbook).
- Hashing and thumbnails run off the UI thread / in the worker container with CPU limits so the laptop stays cool.

## 11. Risks & mitigations
| Risk | Mitigation |
|---|---|
| tsnet on Android is heavier or less stable than expected | Spike 4.0 is a hard gate; fallback keeps system Tailscale. |
| iOS cannot run the tunnel in background | iOS is deferred; foreground-only access is acceptable there. |
| Battery drain from background sync | WorkManager constraints, tunnel only while uploading, daily mobile cap. |
| Android scoped storage / delete prompts differ by OS version | Free up space only on Android 11+; feature flag; manual QA matrix. |
| Plug has no energy metering or loses Wi-Fi | Recommend metering models (Shelly Plug S Gen3 / Tasmota with energy); gaps are shown, never fabricated. |
| Laptop battery stays at 100 % on AC and degrades | Show charge-limit state; document setting a charge limit in the OS/BIOS. |
| Large initial backup (tens of GB) saturates tunnel | Prefer LAN for the first run; sync screen suggests it; resumable uploads. |

## 12. Design deltas to apply to the prototype (from the confirmed answers)
- Sync: add "Free up space" row (off by default) with a separate manual "Clear backed-up media" action showing the amount reclaimable.
- Gallery: lock badge for private items; "Make private" in detail panel; per-account default under Settings.
- Usage: "Add metric" flow (name, unit, manual or plug source); electricity labeled "Smart plug · real kWh".
- Pair: show plug/agent setup as a later admin step, not in the phone flow.

## 13. Open items
- Which plug model (needs energy metering) and its LAN address.
- Whether to keep the Tailscale account hosted or move to Headscale later (design supports either; tsnet works with both).
- iOS timing, after Phase 5 acceptance.

## 14. Implementation status and deviations

Delivered in one change: API (devices/pairing, media, usage, host health, agent), Flutter app (five-tab layout with More, Gallery, Sync, Server tabs Health/Usage/Services, Devices/pairing), `native/homeops-net` sidecar, compose profiles `anywhere` and `health`, runbook `docs/runbooks/anywhere-access.md`.

Deviations from the plan above:
- `media_items.sha256` is stored as lower-case hex `text` (CHECK-constrained), not `bytea` — simpler to log, compare and send over the API.
- Phone navigation is `Home · Bills · Gallery · Server · More`; Grocery, Shopping, Reminders, Notes, Sync and Settings live under **More** on phones and in the sidebar on desktop. Existing screens are unchanged.
- The Docker service list is the **Services** tab of the Server screen.

Not done (tracked as follow-ups): Android tsnet library (spike 4.0), background sync while the app is closed, scoped-storage delete prompt, video thumbnails, certificate pinning, bundling `homeops-net` into release packages, iOS.

Verified in CI-style runs here: API tests incl. visibility matrix and resumable uploads against Postgres, Flutter analyze/tests, Go tests, compose config. **Not verified** on real hardware: a real tailnet, a real Shelly/Tasmota plug, a real Android device.
