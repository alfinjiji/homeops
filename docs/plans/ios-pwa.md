# iPhone web app (PWA) — Implementation Plan
Status: Approved · Build order: 2 of 2 · Date: 2026-12-21 · Type: Feature

> **Progress:** the installable app is delivered (FR-1, FR-2; see
> `docs/runbooks/web-app.md`). Still open: camera scanning (FR-3), photo
> backup (FR-4 to FR-6) and push reminders (FR-7). The API no longer sends
> CORS headers: the web app is same-origin. A future migration here takes the
> next free number, not `005`.

## 1. Summary
Give the iPhone 12 (iOS 18.4 or later) HomeOps as an installable web app built from the existing
Flutter code, served by the home server over its Tailscale HTTPS address, with a manual
"Back up now" and web push reminders.

## 2. Requirements
### Functional
- FR-1 The app installs to the Home Screen and opens full screen.
- FR-2 Sign-in, bills, receipts, grocery, shopping, notes, reminders, gallery, server screens and settings work.
- FR-3 Barcode and QR scanning work with the iPhone camera.
- FR-4 "Back up photos" uploads items selected in the Photos picker.
- FR-5 "Back up folder" uploads the photos and videos in a folder picked from the Files app.
- FR-6 Files already uploaded are not stored again; other file types are skipped and listed.
- FR-7 Reminders arrive as iPhone notifications.

### Non-functional
- NFR-1 Reachable only over the tailnet; no public exposure.
- NFR-2 A 1 GB video uploads without the tab crashing, and resumes after an interruption.
- NFR-3 Android and desktop builds behave as before.

### Not possible on iOS (stated to and accepted by the user)
Automatic or background backup, deleting photos from the phone, remembering a picked folder,
the built-in tunnel, picking a Photos album as a folder.

### Assumptions & open questions
- Assumption: the iPhone runs the Tailscale app and always uses `https://<server>.<tailnet>.ts.net/app/`,
  at home too (push and install need HTTPS).
- Open: does iOS hand over identical bytes each time the same photo or video is picked? Task 1 answers it.

## 3. Architecture
### Current state
- No `apps/homeops/web`; platforms are android, ios, linux, macos, windows.
- Native-only calls (`dart:io`, `Platform`): `apps/homeops/lib/app.dart:89-140`, `cache_store.dart:25-35`,
  `local_media.dart:75-108`, `net_bridge.dart:113-116`, `app_updater.dart`, `update_check.dart:8-9`,
  `update_banner.dart`.
- The API already sends CORS headers (`services/api/lib/src/app.dart:95-98`) and the Tailscale sidecar already serves HTTPS
  (`infra/tailscale/serve.json`).

### Design
```mermaid
flowchart LR
  iPhone -->|HTTPS over tailnet| TS[tailscale serve] --> C[Caddy]
  C -->|/app/*| W[static web build]
  C -->|everything else| API
  API -->|Web Push| APNs[Apple push service] --> iPhone
```
| Decision | Options | Choice | Why |
|---|---|---|---|
| Client | Flutter web, separate web app | Flutter web | One codebase, same screens |
| Hosting | `/app/` on same origin, separate port | `/app/` | One certificate, no clash with API paths, no CORS |
| Where to build | on the server, in CI | CI release asset | The server has 1.8 GB RAM |
| Platform code | `kIsWeb` checks, conditional imports | conditional imports for storage, media and bridge | Keeps native code out of the web build |
| Service worker | Flutter's default, own | own `web/sw.js` | Needed for push |

## 4. Data / DB design
Migration `005_web_push.sql` (004 is used by the storage plan; renumber if this ships first).

`push_subscriptions`: `id uuid PK`, `user_id uuid NOT NULL FK users ON DELETE CASCADE`,
`endpoint text NOT NULL UNIQUE`, `p256dh text NOT NULL`, `auth text NOT NULL`,
`created_at timestamptz NOT NULL default now()`, `last_success_at timestamptz NULL`. Index on `user_id`.

`notification_deliveries.channel`: extend the CHECK (`001_init.sql:228`) with `'webpush'`.
Delete a subscription when the push service answers 404 or 410. Rollback: drop the table and restore the CHECK
after deleting `webpush` rows.

## 5. API / interfaces
| Endpoint | Auth | Request → response | Errors |
|---|---|---|---|
| `GET /push/key` | user | → `{public_key}` | 404 when push not configured |
| `POST /push/subscriptions` | user | `{endpoint,keys:{p256dh,auth}}` → 201 | 422 invalid or non-HTTPS endpoint |
| `DELETE /push/subscriptions` | user | `{endpoint}` → 200 | 404 |

Config: `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT`. The reminder tick (`workers.dart`) gains a
`webpush` channel using the same claim-first pattern as Telegram. Upload endpoints are reused unchanged.

## 6. UI design
- Login: no server-URL field on web (uses the page's own origin); no QR pairing.
- First visit in Safari: a card explaining "Share → Add to Home Screen".
- Backup screen (web variant of `sync_screen.dart`):
```
 Back up
 [ Select photos ]   [ Pick a folder ]
 Uploading 12 of 80  ███░░░░░  Keep this screen open
 Done: 70 uploaded · 8 already saved · 2 skipped (not photo/video)
```
  States: idle, hashing, uploading, paused (connection lost) with "Resume" after re-picking, done, storage offline.
- Settings: "Enable notifications" button (permission must come from a tap); hidden items: app updates,
  automatic sync, free up space.

## 7. Implementation plan
### Phase 1 — Spike (S)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 1 | Web build and a test page on the real iPhone | `apps/homeops/web/` | — | Recorded: build result, same-photo/video hash stability, folder pick, 1 GB hashing time and memory, camera scan, and whether a picked photo and video keep their capture date in `lastModified` (it sets the library folder and timeline order). Go/no-go before Phase 2 | M |

### Phase 2 — Usable web app (M)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 2 | Web implementations for cache, tokens, device name; hide native-only features | `cache_store.dart`, `app.dart`, `update_banner.dart`, `net_bridge.dart` | 1 | All FR-2 screens work; Android tests still pass | M |
| 3 | Safe token refresh across tabs | `api_client.dart` | 2 | Two open tabs do not sign each other out (reuse revokes the session, `api_client.dart:220`) | S |
| 4 | Manifest, icons, service worker | `apps/homeops/web/` | 2 | Installs to Home Screen, opens full screen, updates after a release | S |
| 5 | CI web asset, fetch script, Caddy `/app/` | `.github/workflows/`, `infra/Caddyfile`, `infra/web/` | 2 | Opens at the ts.net address from mobile data; rendering engine and fonts are self-hosted (build flag `(verify)`) and the app loads with the CSP enabled | M |

### Phase 3 — Back up now (M)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 6 | Browser media source: multi-select and folder | `local_media.dart` (web variant) | 2 | Both pickers return photos and videos; others listed as skipped; items keep their real capture date (read from EXIF/video metadata if `lastModified` is wrong) | M |
| 7 | Chunked hashing and resumable upload | `sync_engine.dart` | 6 | NFR-2 met; repeating a run uploads 0 files | M |
| 8 | Web backup screen | `sync_screen.dart` | 7 | All states render; screen stays awake during upload where supported | S |

### Phase 4 — Web push (M)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 9 | Table, endpoints, VAPID config | migration, `app.dart`, new `push.dart` | — | Subscribe and unsubscribe tested | S |
| 10 | Send from the reminder tick | `workers.dart` | 9 | One notification per reminder per user; dead subscriptions removed | M |
| 11 | Permission button and service-worker handler | settings, `web/sw.js` | 4, 9 | A test reminder appears on the locked iPhone | S |

## 8. Testing strategy
- API: subscription validation, delivery dedupe, 410 cleanup, with a fake push sender.
- Flutter: web media source and backup states; existing tests stay green; `flutter build web` added to CI.
- On the iPhone: install, sign-in, scan, both backups twice (no duplicates), interrupted upload, notification.

## 9. Security, performance & ops
- A refresh token kept in the browser is exposed to any script injection: serve only the app's own assets and set a Content-Security-Policy.
- Accept only HTTPS push endpoints on known push hosts, so the server cannot be made to call arbitrary URLs.
- Reminder text passes through Apple's push service, encrypted to the device.
- If the Tailscale access rules are tightened later, they must still allow your own devices to reach the server on 443.
- Roll back by removing the `/app/` route.

## 10. Risks
| Risk | Impact | Likelihood | Mitigation |
|---|---|---|---|
| iOS converts media on each pick, creating duplicates | High | Medium | Task 1; if confirmed, prefer folder backup from Files or revisit a native app |
| Large videos are slow or crash Safari | High | Medium | Chunked hashing; size warning |
| Uploads stop when the screen locks | Medium | High | Wake lock, resume, clear message |
| A package has no web support (`(verify)` in task 1) | Medium | Medium | Stub behind conditional imports |
| No mature Dart web-push library (`(verify)`) | Medium | Medium | Check before task 9; fall back to the existing Telegram channel |

## 11. Out of scope / suggestions
Native iOS app; offline editing; an iOS Shortcut for scheduled uploads.
