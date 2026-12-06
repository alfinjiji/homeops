# HomeOps (Home Server + Household Ops) — Implementation Plan
Status: Approved · Date: 2026-12-06 · Type: Greenfield
Artifact: docs/plans/homeops-plan.html (standalone HTML rendering, opened in the browser pane)

## 1. Summary
HomeOps is a self-hosted household app, built once in Flutter for Android, iOS and desktop, backed by a Dart API + PostgreSQL running in Docker Compose on the user's Linux home server and reached only over LAN/VPN (e.g. Tailscale/WireGuard). Phase 1 delivers the daily-value core: bill tracking with last-paid/due history (electricity, waste, internet…), reminders, notes, and grocery stock with low-stock/expiry flags and a shopping list. Phase 2 adds home-server management (Docker containers) on the same host. The repo today is empty except `# homeops` (`README.md:1`), so no existing conventions constrain stack or layout.

## 2. Requirements
### Functional
- FR-1 Auth & household: first admin bootstrapped by operator; admin invites members; members log in with email + password, refresh-token rotation; roles `admin`/`member`; per-user timezone, household default currency + timezone.
- FR-2 Bills: CRUD bills (electricity, waste management, water, internet…) with provider, interval (`interval_months` 1/3/6/12/custom), anchor due day, expected amount (nullable) and currency; mark an occurrence paid with actual amount, paid date, method, reference, paid-by; list shows next due, **last paid date/amount**, overdue state; full payment history per bill. Fixed and variable bills use the same model.
- FR-3 Reminders: standalone reminders; bill reminders at configurable lead days (e.g. 7/1/0 days before due, 09:00 household time); grocery expiry alerts; one shared in-app reminder inbox (complete/snooze); on-device local notifications mirrored from synced data; Telegram delivery to linked members. No duplicate deliveries.
- FR-4 Notes: CRUD notes (title, body, pinned, tags, author/last editor), search, archive (soft delete).
- FR-5 Grocery stock: items with quantity, unit, storage location (pantry/fridge/freezer/other), low-stock threshold, optional expiry date; consume/restock/adjust actions recorded as stock movements; computed `low` and `expiring soon/expired` flags.
- FR-6 Shopping list: manual items plus one-tap generation from low-stock items (needed qty = threshold − qty, editable); check off an item optionally restocks it by the bought quantity.
- FR-7 Dashboard: today’s aggregate — overdue bills, bills due within 7 days, expiring/expired items, low-stock count, open reminders, recent payments.
- FR-8 Server management (Phase 2): view Docker hosts/services and status (running/exited/health, stale-data warning); admin-only start/stop/restart of allow-listed services with confirmation and audit rows; alerts when a service is down/unhealthy or disk/CPU thresholds are sustained.
- FR-9 Settings & linking: household members/invites, currency/timezone, Telegram link code per user, notification channel preferences.
- FR-10 Export & backup hooks: CSV export of bill payments and grocery stock; nightly DB backup operated by the Compose stack (see §9).

### Non-functional
- NFR-1 Self-hosted privacy: no public registration, no port-forwarding; all access via LAN/VPN; no third-party analytics; Telegram is the only external data path and is opt-in per user.
- NFR-2 Offline tolerance: phone/desktop keep a local read cache; bills/grocery/notes/reminders readable with server/VPN down; stock adjustments queued and synced on reconnect.
- NFR-3 Performance: usable on low-end Android; dashboard/list APIs paginated; server snapshot polling must not overload the host.
- NFR-4 Money/date correctness: money as integer minor units + ISO currency code (never float); due-date recurrence clamped at month end (31 Jan → 28 Feb); all instants stored UTC, displayed in user/household timezone.
- NFR-5 Accessibility/i18n-ready: semantic labels, scalable text, colour-independent status (icon + text); strings centralised, en-US formatting via `intl` in MVP, no hard-coded locales in domain code.
- NFR-6 Recoverability: daily encrypted off-host DB backup, documented restore drill, healthchecks on every container.

### Out of scope
Barcode scanning (Phase 3), receipt OCR/attachments (Phase 3), bank/autopay integration, email notification channel (Phase 3, adapter-designed), multi-household switching UI, OS provisioning/patching of the server, smart-home/IoT, public cloud sync.

### Assumptions & open questions
- Assumption: one household (`households` row seeded “Home”), but membership is modelled many-to-many so a second household needs no migration.
- Assumption: one Linux Docker Compose host in Phase 2; additional hosts later reuse the `server_hosts` agent model.
- Assumption: VPN is Tailscale or WireGuard supplied by the user; HomeOps only assumes devices can reach the host’s HTTPS name/IP.
- Assumption: grocery item = one stock line with one expiry date; same product at different expiry = separate lines in Phase 1 (batch model in Phase 3).
- Open question (non-blocking, default in brackets): default currency and timezone [set at first bootstrap]; bill anchor means “due day of month” [yes]; Telegram bot already created? [create during Phase 1 task 1.8].

## 3. Architecture
```
Flutter app (Android/iOS/Windows/Linux/macOS)
  │  HTTPS (LAN or VPN only) · JWT access + rotating refresh
  ▼
Caddy ──► Dart API (Shelf) ──► PostgreSQL 16
   │           │
   │           ├─ reminder worker (in-API scheduler tick)
   │           └─ Telegram bot module (outbound long-poll, no public webhook)
   └─► Phase 2: API ──► docker-socket-proxy ──► Docker Engine (allow-listed reads/actions)
```
- Components: `apps/homeops` Flutter client; `services/api` Dart Shelf REST API + workers; `packages/homeops_shared` domain types (Money, recurrence, errors) shared client/server; `infra/` Compose stack (api, db, Caddy, backup sidecar; Phase 2 adds socket-proxy). All containers on a private Compose network; only Caddy publishes ports, DB never does.
- Key decisions:

| Decision | Options considered | Choice | Why |
|---|---|---|---|
| Client | Flutter everywhere; PWA+Tauri; Expo+Tauri | **Flutter (user choice)** | One Dart codebase for mobile+desktop; good local notifications, secure storage, SQLite cache. Trade-off accepted: Dart backend becomes attractive. |
| Backend | Dart Shelf; Node/TS; Go; self-hosted Supabase | **Dart Shelf + PostgreSQL** | Same language/shared domain package as client; Supabase rejected as too heavy/opinionated for a single-host household box; TS/Go would split the codebase. |
| DB | PostgreSQL; SQLite | **PostgreSQL 16 container** | Concurrent household writes, JSONB/tags, transactions for stock movements + occurrence generation, easy `pg_dump` backup. Volume-persisted. |
| Remote access | LAN only; VPN only; public/cloud | **LAN + user VPN, Caddy TLS** | Private by construction; Shopping-list use away from home works over VPN; no exposure to internet scanning. |
| Auth | Open registration; bootstrap admin + invites | **Bootstrap + invites, JWT + rotating refresh** | No strangers can self-register even if VPN misconfigured; refresh reuse revokes the session family. |
| Reminders | Compute-on-read; materialised inbox | **Materialised `reminders` rows + deliveries table** | Snooze/complete/dedupe/audit need durable state; worker generates idempotently (`UNIQUE` keys), channels fan out from one source of truth. |
| Grocery expiry | One date per item; batches | **One date per item (Phase 1)** | Covers the common case; batches designed as Phase 3 migration, see §11. |
| Server control | Raw `docker.sock` in API; socket-proxy | **Socket-proxy, allow-list (Phase 2)** | API never holds the Docker socket; proxy restricts verbs/projects; admin-only + audited actions. |
| Notifications | In-app only; email; Telegram; ntfy | **In-app + on-device + Telegram (user choice)** | Works offline (local), works away (Telegram long-poll needs no inbound webhook/firewall opening), no push-provider dependency. Email/ntfy are adapter adds later. |

## 4. Data / DB design
Conventions: `id uuid PK`, `created_at/updated_at timestamptz` (UTC), soft-delete via `archived_at` where noted, money `*_cents bigint` + `currency char(3)`, quantities `numeric(12,3)`. Migrations are ordered SQL files applied by a migrate-on-boot runner; each migration ships with its down migration for dev/test (prod rollback = restore backup + previous image).

```mermaid
erDiagram
  HOUSEHOLDS ||--o{ HOUSEHOLD_MEMBERS : has
  USERS ||--o{ HOUSEHOLD_MEMBERS : joins
  USERS ||--o{ SESSIONS : owns
  HOUSEHOLDS ||--o{ BILLS : tracks
  BILLS ||--o{ BILL_OCCURRENCES : charges
  USERS ||--o{ BILL_OCCURRENCES : pays
  HOUSEHOLDS ||--o{ GROCERY_ITEMS : stocks
  GROCERY_ITEMS ||--o{ STOCK_MOVEMENTS : ledger
  HOUSEHOLDS ||--o{ SHOPPING_LISTS : has
  SHOPPING_LISTS ||--o{ SHOPPING_ITEMS : contains
  GROCERY_ITEMS ||--o{ SHOPPING_ITEMS : sourced_from
  HOUSEHOLDS ||--o{ REMINDERS : receives
  REMINDERS ||--o{ NOTIFICATION_DELIVERIES : delivered_via
  USERS ||--o{ REMINDERS : assigned_or_created
  HOUSEHOLDS ||--o{ NOTES : has
  HOUSEHOLDS ||--o{ SERVER_HOSTS : monitors
  SERVER_HOSTS ||--o{ SERVER_SERVICES : snapshots
  USERS ||--o{ SERVER_ACTIONS : performs
  USERS ||--o{ INVITES : invites
```

| Table | Key columns (type, null, default) | PK/FK, unique, indexes & why |
|---|---|---|
| `households` | name text NN; timezone text NN `'UTC'`; default_currency char(3) NN | PK id. Singleton seeded at bootstrap. |
| `users` | email citext NN; display_name text NN; password_hash text NN (Argon2id); telegram_chat_id bigint NULL; telegram_link_code_hash text NULL + expiry; timezone text NULL; is_active bool NN true | PK id; `UNIQUE(email)`. |
| `household_members` | household_id NN; user_id NN; role text NN check(`admin`,`member`) | PK(household_id,user_id); FKs. Authorises every household-scoped row. |
| `sessions` | user_id NN; refresh_token_hash text NN; expires_at NN; revoked_at NULL; device_label text NULL | PK id; `UNIQUE(refresh_token_hash)`; idx user_id. Rotation + reuse detection. |
| `invites` | household_id NN; email citext NN; code_hash text NN; role text NN `'member'`; expires_at NN; invited_by FK; accepted_at NULL | `UNIQUE(code_hash)`; idx email. 48 h expiry. |
| `categories` | household_id NN; kind text NN check(`bill`,`grocery`); name text NN; icon text NULL; sort_order int NN 0 | PK id; `UNIQUE(household_id,kind,name)`; idx household+kind. Seeds: Electricity, Waste, Water, Internet…, Pantry/Fridge/Freezer as grocery locations preset (§6). |
| `bills` | household_id NN; category_id FK NULL; name text NN; provider text NULL; account_ref_masked text NULL; interval_months int NN ≥1; anchor_day int NN 1–31; expected_amount_cents bigint NULL; currency char(3) NN; reminder_lead_days int[] NN `{7,1,0}`; payment_method_default text NULL; notes text NULL; is_active bool NN true; archived_at NULL | PK id; idx(household_id,is_active). |
| `bill_occurrences` | bill_id NN; period_start date NULL; period_end date NULL; due_date date NN; expected_amount_cents bigint NULL; paid_amount_cents bigint NULL; paid_at date NULL; status text NN check(`upcoming`,`due`,`paid`,`partial`,`overdue` derived on read for display); payment_method text NULL; reference text NULL; paid_by FK users NULL; note text NULL | PK id; `UNIQUE(bill_id,due_date)` (idempotent generation); idx(bill_id,due_date DESC) for last-paid/history; idx(status via paid_at IS NULL, due_date) for overdue queries. |
| `grocery_items` | household_id NN; category_id FK NULL; name text NN; location text NN check(`pantry`,`fridge`,`freezer`,`other`); unit text NN (canonical list + free text); quantity numeric(12,3) NN 0; low_stock_threshold numeric NULL; expiry_date date NULL; notes text NULL; archived_at NULL | PK id; `UNIQUE(household_id, lower(name), location)`; idx(household_id,location). Qty mutated only transactionally with a movement row. |
| `stock_movements` | grocery_item_id NN; delta numeric(12,3) NN ≠0; kind text NN check(`restock`,`consume`,`adjust`,`expired`,`purchase`); actor_id FK NN; shopping_item_id FK NULL; note text NULL; created_at NN | PK id; idx(item_id,created_at DESC). Immutable ledger = audit. |
| `shopping_lists` | household_id NN; name text NN; status text NN check(`open`,`done`) | PK id; idx(household_id,status). |
| `shopping_items` | list_id NN; grocery_item_id FK NULL; name text NN (snapshot); quantity_needed numeric(12,3) NULL; unit text NULL; checked bool NN false; checked_by/at NULL; added_by FK NN | PK id; idx(list_id,checked). |
| `notes` | household_id NN; title text NN; body text NN `''`; pinned bool NN false; tags text[] NN `{}`; author_id FK NN; last_editor_id FK NN; archived_at NULL | PK id; idx(household_id,pinned,updated_at DESC); trigram/GIN on title+body for search. |
| `reminders` | household_id NN; kind text NN check(`bill`,`standalone`,`expiry`,`low_stock`,`server`); title text NN; body text NULL; scheduled_for timestamptz NN; status text NN check(`pending`,`done`,`snoozed`); snoozed_until timestamptz NULL; bill_id FK NULL; bill_occurrence_id FK NULL; grocery_item_id FK NULL; assigned_to FK users NULL; created_by FK users NULL; completed_by/at NULL; dedupe_key text NN | PK id; `UNIQUE(dedupe_key)`; idx(household_id,status,scheduled_for). Worker upserts by dedupe_key (e.g. `bill:{occurrenceId}:{leadDays}`). |
| `notification_deliveries` | reminder_id NN; channel text NN check(`in_app`,`local`,`telegram`); recipient_id FK users NULL (null=inbox); status text NN check(`sent`,`failed`,`skipped`); external_id text NULL; error text NULL; sent_at timestamptz NULL | PK id; `UNIQUE(reminder_id,channel,recipient_id)`; idx(status,sent_at). |
| `server_hosts` (P2) | name text NN; hostname text NN; agent_last_seen_at timestamptz NULL; meta jsonb NN `{}` | PK id; `UNIQUE(hostname)`. |
| `server_services` (P2) | host_id NN; compose_project text NN; service_name text NN; container_name text NULL; image text NULL; status text NN; health text NULL; cpu_percent numeric NULL; mem_bytes bigint NULL; snapshot_at timestamptz NN | PK id; `UNIQUE(host_id,service_name)`; idx(host_id,status). Lower-case status normalised by poller. |
| `server_actions` (P2) | host_id NN; service_name text NN; action text NN check(`start`,`stop`,`restart`); actor_id FK NN; status text NN check(`requested`,`succeeded`,`failed`); error text NULL; finished_at NULL | PK id; idx(service_name,created_at DESC). Immutable audit. |
| `audit_events` | household_id NN; actor_id FK NN; entity text NN; entity_id uuid NN; action text NN; payload jsonb NN `{}` | PK id; idx(entity,entity_id). Bill paid/deleted, member role changes, settings changes. |

Data rules: every household row checked against `household_members` in the repository layer (no cross-household reads); list endpoints filter `archived_at IS NULL`; deletes of bills/items are archive, occurrences/movements/actions are never deleted; PII limited to email/display name/Telegram id; password hashes and token hashes never leave the API.

## 5. API / interfaces
Style: REST JSON under `/api/v1`, OpenAPI 3.1 published by the API, `ProblemDetails`-style errors `{code,message,details?}`, cursor pagination (`?limit=50&cursor=…` → `{items,next_cursor}`), `Authorization: Bearer` access tokens (15 min) + rotating refresh tokens. Permission column: `A`=admin, `M`=any member.

| Method & path | Auth | Request → Response | Errors |
|---|---|---|---|
| `POST /auth/login` | — | `{email,password}` → `{access_token,refresh_token,user,household}` | 401 `invalid_credentials`; 429 rate-limited |
| `POST /auth/refresh` · `POST /auth/logout` | refresh token | rotate / revoke session family | 401 reuse → all sessions of that family revoked |
| `POST /invites` · `POST /invites/accept` | A / code | create 48 h invite / set password+join | 409 email exists; 410 expired code |
| `GET/POST/PATCH/DELETE /bills` | M (delete A) | bill CRUD; PATCH changes interval/anchor → future occurrences regenerated, paid ones untouched | 422 invalid anchor/interval |
| `GET /bills/{id}` | M | bill + `last_paid{paid_at,paid_amount_cents,currency}` + next occurrence + history page | 404 |
| `GET /bills/{id}/occurrences` | M | paginated occurrences, newest due first | 404 |
| `POST /bills/{id}/occurrences/{oid}/pay` | M | `{paid_amount_cents,paid_at,payment_method,reference,note}` → occurrence + auto-created next occurrence | 409 already paid |
| `GET/POST/PATCH/DELETE /grocery-items` | M | item CRUD + computed `is_low_stock`,`expiry_status` | 409 duplicate name+location |
| `POST /grocery-items/{id}/adjust` | M | `{delta,kind,note}` transactional qty+movement; queued client-side when offline | 422 resulting qty < 0 unless kind=`adjust` with reason |
| `GET/POST/PATCH /shopping-lists`, `…/items`, `POST /shopping-lists/from-low-stock` | M | lists/items; from-low-stock builds open list from `quantity < threshold` | 409 open list already generated today |
| `GET/POST/PATCH/DELETE /notes?search=` | M | notes CRUD, pin, archive | 404 |
| `GET /reminders?status=pending` · `POST /reminders/{id}/complete|snooze` · `POST /reminders` | M | inbox; snooze `{until}`; create standalone | 409 already completed |
| `POST /settings/telegram/link-code` · bot `/link <code>` (Telegram) | M | 6-digit code (10 min) → stores `chat_id` on user | 410 expired code |
| `GET/PATCH /household`, `GET/POST/PATCH /household/members` | M / A writes | timezone, default currency; member list/role/deactivate | 403 non-admin write |
| `GET /dashboard` | M | one aggregate payload for FR-7 (no N+1 client calls) | — |
| `GET /server/hosts`, `GET /server/services?host=` | M (P2) | snapshots + `snapshot_at`, stale flag >90 s | 503 agent unreachable (stale data still returned flagged) |
| `POST /server/services/{name}/start|stop|restart` | A (P2) | `{confirm:true}` → audit row + action result | 403 member; 422 not allow-listed; 502 Docker error recorded |
| `GET /health` | — | `{status,db,version}` for Compose healthchecks | 503 db down |
| `GET /export/bill-payments.csv`, `GET /export/grocery.csv` | M | streamed CSV | — |

Client contracts: `homeops_shared` owns Money/date/recurrence validators used by both sides; server is authoritative for money, recurrence and computed flags — the client never computes amounts to display as truth.

## 6. UI design (if UI in scope)
One Flutter app, responsive shell: bottom navigation on phones (<720 dp), navigation rail/sidebar on desktop/tablet. Global states on every list: loading skeleton, empty (+first-run CTA), error with retry, offline banner (“showing cached data from …”), no-permission for admin-only actions.

Screens & flow: Login → (invite accept) → Dashboard ⇄ Bills → Bill detail → Mark paid sheet; Dashboard ⇄ Grocery → Item detail/adjust sheet; Shopping; Reminders inbox; Notes; Server (P2); Settings. Mark-paid and adjust are modal sheets usable one-handed on mobile.

Dashboard (phone):
```
┌──────────────────────────────┐
│ HomeOps      🔔 3    🏠      │
│ Wed 10 Dec                   │
│ ⚠ Overdue                    │
│  Electricity  ₹1,240  2d late │
│ ⏰ Due this week             │
│  Waste mgmt   ₹450   Fri     │
│  Internet     ₹799   Sun     │
│ 🥛 Expiring / low stock      │
│  Milk ×1  exp tomorrow       │
│  Rice  0.4kg  below min      │
│ 📝 Recent: Water paid ₹620   │
└──────────────────────────────┘
```
Bill detail: header (provider, next due big, expected), “Last paid” card (date, amount, method, by whom), Mark paid button, history list, reminder lead-days editor, recurrence editor (admin affordance hidden for members is *not* used — members may edit bills; only member management/server actions are admin-only).

Per-screen essentials: Grocery uses location chips (All/Pantry/Fridge/Freezer) + search, each row shows qty+unit, expiry badge (red expired / amber ≤3 days), low-stock dot, inline +/− that opens the adjust sheet (never silent edits); Shopping list has checkboxes and “Add low-stock items” button; Reminders inbox is the bell screen with Complete/Snooze(1d,1w,custom); Notes is a simple two-pane list/editor on desktop, stacked on mobile, pin + tag chips + search field; Settings groups Household, Members (admin), Telegram linking (“Send /link 482913 to @HomeOpsBot”), Notifications, Backup status (read-only info from `/health`/build info).

Hi-fi prototype available via eng-ui-prototype (Phase 4 handoff option).

## 7. Implementation plan
Sizes: S ≤½ day, M ≈1 day, L = split before starting. Phase 1 = smallest useful slice; Phases 2–3 only start after the previous phase passes its acceptance criteria on the real host.

### Phase 1 — Core household ops (bills/grocery/reminders/notes) — est. 11 tasks
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 1.1 | Monorepo scaffold: Flutter app (android/ios/linux/windows), Dart API, shared package, infra Compose+Caddy+`.env.example`, CI (analyze/test/build) | `apps/`, `services/`, `packages/`, `infra/` | — | App builds/runs on Android + one desktop OS; `docker compose up` gives `/health` 200 behind Caddy | M |
| 1.2 | DB migrations Phase-1 tables (§4), seed household/categories/units, bootstrap-admin CLI | `services/api/migrations/` | 1.1 | Migrate up on empty PG; down/up clean in CI; admin bootstrap creates 1 household+admin | M |
| 1.3 | Auth & household API: login/refresh-rotation/logout, invites, members/roles, settings (§5) | `services/api` auth+household modules | 1.2 | Invite→accept→login works; refresh reuse revokes family; member role change admin-only (403 tests) | M |
| 1.4 | Shared domain: Money, recurrence next-due (anchor clamp, interval months), overdue/last-paid logic + unit tests | `packages/homeops_shared` | 1.1 | Tests cover 31 Jan→Feb clamp, leap year, quarterly bills, partial→paid transitions | S |
| 1.5 | Bills API: CRUD, occurrence generation (create next on pay), pay endpoint, last-paid/history, audit | `services/api` bills module | 1.3, 1.4 | Electricity variable + internet fixed fixtures pass; paying creates next occurrence exactly once (unique constraint) | M |
| 1.6 | Grocery + shopping API: items, transactional adjust+movement, low-stock/expiry computation, lists, from-low-stock, CSV export | `services/api` grocery module | 1.3 | Adjust cannot go negative (except reasoned adjust); movement ledger matches qty after scripted sequence | M |
| 1.7 | Notes + reminders API: notes CRUD/search; reminder worker tick (bill leads, expiry, low-stock dedupe), inbox complete/snooze | `services/api` notes+reminders | 1.5, 1.6 | Seeded due bill yields exactly its lead-day reminders; re-running tick creates none (dedupe_key) | M |
| 1.8 | Telegram module: bot long-poll loop, `/link` code flow, delivery with retry/backoff + deliveries rows | `services/api` notify module | 1.7 | Linked user receives test reminder; failure retries ≤3 then `failed` row; bot token only from env | S |
| 1.9 | Flutter shell: go_router, secure storage session, Dio refresh interceptor, Drift read-cache, offline banner + queued stock adjusts, local-notification scheduling from cached/dash data | `apps/homeops` core | 1.3 | Kill server/VPN: app opens cached bills/grocery and queues an adjust; reconnect syncs queue exactly once; local notification fires for a cached due bill | L→split 1.9a shell/auth, 1.9b cache/sync |
| 1.10 | Flutter bills+grocery+shopping screens (dashboard data wired here too) | `apps/homeops` features | 1.5, 1.6, 1.9 | Mark-paid sheet pays variable amount; grocery +/− flows; shopping check-off offers restock | M |
| 1.11 | Flutter dashboard, reminders inbox, notes, settings (members, Telegram link, currency/tz) | `apps/homeops` features | 1.7, 1.8, 1.9 | Dashboard matches `/dashboard` fixture; snooze persists; link-code UI completes 1.8 flow | M |
| 1.12 | Ops hardening: nightly `pg_dump`→encrypted backup (age/rclone to off-host target) + retention 14 d, restore runbook + drill, log redaction, rate-limit login | `infra/backup/`, `docs/runbooks/` | 1.1 | Restore drill on a clean container reproduces bills/grocery; login rate-limit test | M |

### Phase 2 — Home-server management (Docker on the same host) — est. 6 tasks
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 2.1 | Socket-proxy service + allow-list config; API poller snapshots (30 s) into `server_hosts/services` | `infra/`, server module | 1.12 | API container has no docker.sock; poller populates rows; proxy rejects non-allow-listed verbs | M |
| 2.2 | Server read API + stale semantics (§5) | `services/api` server module | 2.1 | Down host still returns last snapshot flagged stale; member can read | S |
| 2.3 | Server actions API: start/stop/restart, admin-only, confirm payload, `server_actions` audit, error capture | `services/api` server module | 2.2 | Member gets 403; non-allow-listed gets 422; each attempt writes exactly one audit row | M |
| 2.4 | Flutter Server screen (status cards, health, uptime-ish snapshot time, admin action buttons with typed confirmation) | `apps/homeops` server feature | 2.2, 2.3 | Restart a test container from phone and desktop; UI pending→success/error states | M |
| 2.5 | Server alerts: exited/unhealthy, disk >85 %, CPU >90 % sustained 5 min → `kind=server` reminder + Telegram, cooldown dedupe | worker | 2.1 | Killing test container alerts once, not every tick; recovery clears open alert | S |
| 2.6 | Safety tests: fake Docker API integration, allow-list/RBAC negatives, proxy config test in CI | tests | 2.3 | CI suite green without a real Docker daemon | S |

### Phase 3 — Enhancements (only after Phase 1–2 accepted) — est. 5 tasks
| # | Task | Acceptance criteria | Size |
|---|---|---|---|
| 3.1 | Grocery batches migration (item → batches with own expiry/qty; item qty = Σ batches) + UI | Two milk batches expire independently; movement ledger preserved | L→split |
| 3.2 | Barcode scan (mobile, `mobile_scanner`) to prefill item name; manual entry always available; no external product DB dependency | Scan→prefilled add-item sheet works offline | M |
| 3.3 | Bill trends (last-12-months spend chart per bill/category) + receipt attachment (files volume, MIME/size limits, member-visible) | Chart matches occurrences fixture; oversize/non-image upload rejected | M |
| 3.4 | Email notification channel adapter (SMTP env-configured) reusing deliveries table | Test reminder emails; failures land in deliveries as `failed` | S |
| 3.5 | Packaged releases: signed Android build + desktop installers, in-app “check for update” pointer to release notes URL | Fresh install/upgrade-over-data both verified on one phone + one desktop | M |

## 8. Testing strategy
- Unit (shared + API domain): recurrence edge cases (month-end clamp, Feb leap, interval 3/12, anchor edits not rewriting paid occurrences), Money parsing/rounding, overdue derivation, low-stock/expiry boundaries (equal-to-threshold is *not* low), reminder dedupe keys, lead-time scheduling across DST (household tz).
- API integration: PostgreSQL testcontainer per module — auth rotation/reuse, RBAC 403s, pay-twice 409, concurrent adjust race (two deltas, qty = ledger sum), from-low-stock idempotency, worker tick idempotency, Telegram fake-bot delivery/retry.
- Widget/mobile: dashboard states (empty/loading/error/offline/no-permission), mark-paid & adjust sheets, navigation rail vs bottom-nav breakpoints, semantics spot-checks.
- E2E: `integration_test`/Patrol happy path (invite→login→add electricity bill→pay→dashboard updates→reminder inbox→Telegram test double) against the real Compose stack on CI-compatible hardware; Phase 2 server actions against a disposable test container.
- Every FR maps: FR-2→1.4/1.5 tests, FR-3→1.7/1.8+1.9 local-notification test, FR-5/6→1.6 ledger test, FR-8→2.6, FR-10→1.12 restore drill.

## 9. Security, performance & ops
- AuthZ: repository-level household scoping; admin-only member management, invites, server actions, bill delete; audit_events for sensitive writes. Input validation at API boundary (shared validators), parameterised SQL only, login rate-limited + generic errors, Argon2id hashes, short-lived access tokens, refresh rotation with reuse-revocation, tokens in OS secure storage (never plain prefs).
- Network/secrets: Caddy is the only published port and binds LAN/VPN interfaces; DB/postgres, Docker proxy (Phase 2) are Compose-network-only; `.env` (mode 600, git-ignored) holds DB password, JWT secret, Telegram token; socket-proxy (Phase 2) never mounts a writable socket into the API.
- Reminders reliability: worker tick every 60 s with `SELECT … FOR UPDATE SKIP LOCKED` claim pattern if scaled later; deliveries unique-key prevents Telegram double-send; local notifications are a mirror — inbox/Telegram remain truth when a device misses scheduling.
- Ops: structured JSON logs with request-id, no secrets/PII in logs; Compose healthchecks; nightly encrypted `pg_dump` (age) to an off-host target with 14-day retention + a documented restore drill each release; container images pinned by digest for the host; upgrade = pull + `docker compose up -d` after backup; rollback = previous image + restore if migration was destructive (migrations are additive-only by policy).

## 10. Risks
| Risk | Impact | Likelihood | Mitigation |
|---|---|---|---|
| Home server/power/internet down → app unreachable via VPN | High | Medium | Offline read cache + queued adjusts (1.9); local notifications already scheduled; status documented honestly in UI |
| Flutter desktop diverges (notifications/file paths) across Windows/Linux/macOS | Medium | Medium | Supported desktop targets = the two OSes actually used (confirm at 1.1); platform code isolated behind small services |
| Telegram outage or bot-token leak | Medium | Low | In-app/local channels unaffected; token rotatable via env; deliveries table shows failures |
| Docker socket misuse in Phase 2 | High | Low | Socket-proxy + allow-list + admin-only + audit (2.1–2.3); no raw socket in API container |
| Recurrence/DST edge cases make a bill due on the wrong day | Medium | Medium | Anchor-clamp rule + DST tests (1.4/§8); occurrence rows are user-visible and editable before paying |
| Single-maintainer bus factor / host SPOF at home | Medium | High | Everything Compose-defined in git; backup+restore runbook (1.12); export CSVs (FR-10) avoid lock-in |
| Grocery “one expiry per item” annoys real usage | Low | High | Accepted Phase-1 limit (§2 assumptions); batches are first Phase-3 task |

## 11. Out of scope / suggestions
Suggestions deliberately **not** in the plan above: Family “who bought/paid” leaderboards (data already supports it via `paid_by`/movement actor — cheap UI add if wanted), ntfy server as a second push channel (adapter slot exists next to Telegram), UPI/bank statement import for bill auto-matching (needs real statements format first), and a read-only web/PWA view for guests (judge after dogfooding Phase 1 for a month).
