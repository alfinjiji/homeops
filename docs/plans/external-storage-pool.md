# External storage pool — Implementation Plan
Status: Approved · Build order: 1 of 2 · Date: 2026-12-21 · Type: Feature

## 1. Summary
HomeOps files currently live in Docker volumes on the server's internal disk. Move them to the two
USB drives, presented as one pool, and show the drives in the app with several views.
The live database stays on the internal disk.

## 2. Requirements
### Functional
- FR-1 Photos, videos, thumbnails, partial uploads, receipts and database dumps are written only to the pool.
- FR-2 Both drives act as one capacity (one copy of each file). A third drive can be added by configuration.
- FR-3 With the pool offline, uploads are refused with a clear message and nothing is written to the internal disk.
- FR-4 The app shows the combined capacity and one card per drive (size, used, free, online/offline).
- FR-5 The app shows space used by type: photos, videos, receipts, database backups, other.
- FR-6 The app shows space used per household member (totals only).
- FR-7 A file list shows stored files, for the whole pool or one drive.
- FR-8 Identical photos/videos uploaded by different members are stored once; each keeps their own entry and privacy setting.
- FR-9 "Free up space" on a phone only deletes files the server can actually read at that moment.

### Non-functional
- NFR-1 Without the storage configuration, the stack behaves as it does today.
- NFR-2 A missing drive must not stop the server from booting.
- NFR-3 Private media stays visible only to its owner in every new view.

### Out of scope
Mirroring/RAID, a second copy of files, formatting or ejecting drives from the app, SMART health,
moving the live database, non-media file uploads.

### Assumptions & open questions
- Assumption: the storage screen is visible to all members; database backups are listed for admins only.
- Decided: with one drive missing, uploads continue to the remaining drive and the app shows "degraded".
- Assumption: the file list shows HomeOps files only, not other files on the drives.
- Open: CasaOS stays installed; is anything in CasaOS or on your network using these two drives?

## 3. Architecture
### Current state (checked 2026-12-21)
- Server the home server: `MEDIADRIVE1` 233 GB and `MEDIADRIVE2` 466 GB, both FAT32, USB (JMicron bridges).
  `MEDIADRIVE1` holds one file, a PDF file.
- Both are in `/etc/fstab` without `nofail`. `devmon@devmon` and CasaOS (`casaos-local-storage`) are running.
- `mergerfs` 2.33.5 is installed. HomeOps holds 0 media items and 0 receipts, so no data migration is needed.
- Media paths derive from `MEDIA_DIR` (`services/api/lib/src/media.dart:44-46`); receipts from
  `RECEIPTS_DIR` (`services/api/lib/src/bills.dart:514`).

### Design
```mermaid
flowchart LR
  D1[disk1 ext4] --> P[mergerfs pool]
  D2[disk2 ext4] --> P
  P -->|/storage bind, rslave| API
  API --> APP[Server → Storage tab]
  P --> B[nightly DB dump]
```
- Host: drives at `/mnt/homeops/disk1|disk2`, pool at `/mnt/homeops/pool`.
- Layout: each drive has `homeops/` (the pool branch) and a marker file `homeops/.disk-<id>`;
  the pool has `.pool`, `media/`, `receipts/`, `db-backups/`.
- Containers: new `infra/docker-compose.storage.yml`, enabled with `COMPOSE_FILE` in `.env`.
  It mounts `/mnt/homeops` at `/storage` and sets `MEDIA_DIR=/storage/pool/media`,
  `RECEIPTS_DIR=/storage/pool/receipts`.

| Decision | Options | Choice | Why |
|---|---|---|---|
| Filesystem | ext4, exFAT, FAT32 | ext4 (user) | No 4 GB limit (API allows 8 GiB, `media.dart:16`), journaled |
| Pooling | mergerfs, LVM, btrfs | mergerfs, `category.create=mfs` | Already installed; losing a drive loses only its files |
| Offline guard | trust mounts, marker files | markers + immutable empty mountpoints | A bind mount otherwise writes silently to the internal disk |
| Who reads disk status | health agent, API | API (`df` + markers on `/storage`) | Works without the `health` profile and knows the markers |
| Dedup across members | skip upload, dedupe after upload | after upload | Skipping would reveal or grant another user's private file by hash |

## 4. Data / DB design
No new tables. `media_items.storage_path` (`003_anywhere_media_usage.sql`) may be shared by several rows.
- New index: `media_items(household_id, sha256)` for the dedupe lookup (migration `004_storage.sql`).
- Deletes are soft (`media.dart`, `delete`), so no file is removed today. Any future purge must first
  check that no other row references the path.
- Rollback: drop the index; remove `COMPOSE_FILE` to return to Docker volumes (files uploaded to the
  pool would need copying back).

## 5. API / interfaces
Paths follow the existing unprefixed style. All require a signed-in household member.

| Endpoint | Response | Errors |
|---|---|---|
| `GET /storage` | `{configured, status: ok\|degraded\|offline, total_bytes, used_bytes, disks:[{id,label,online,total_bytes,used_bytes}]}` | 401 |
| `GET /storage/usage` | `{by_type:[…], by_member:[{user_id,name,bytes,count}]}` | 401 |
| `GET /storage/files?disk=&type=&cursor=` | paged `{items:[{id,type,name,size_bytes,owner_name,disk_id,created_at}]}`; uses `mediaVisibleSql` | 400, 401 |

Changed behaviour:
- Media chunk/complete and receipt upload return `503 storage_offline` when the pool marker is missing.
- `POST /media/verify` returns only hashes whose file is currently readable.
- `POST /media/uploads` answers `exists` only if the file is readable. If all drives are online and the
  file is gone, the upload is accepted again; if a drive is offline, it answers `503`.

Config: `STORAGE_ROOT` (empty = feature off), `STORAGE_DISKS=disk1,disk2`.

## 6. UI design
A fourth tab, **Storage**, on the Server screen (`server_screen.dart`, currently Health/Usage/Services).

```
[Health] [Usage] [Services] [Storage]
 Pool  ████░░░░░░  40 GB of 690 GB        ● OK
 [Drives] [By type] [By member] [Files]
 ┌ disk1 · 233 GB ── ● online ── 12 GB used ┐
 ┌ disk2 · 466 GB ── ● online ── 28 GB used ┐
```
- Files view: drive chips (All, disk1, disk2) and a type filter; tapping a photo opens the existing viewer.
- States: loading, empty, not configured, degraded (names the missing drive), offline, error with retry.

## 7. Implementation plan
### Phase 1 — Data lands on the drives (M)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 1 | Host runbook and setup script | `docs/runbooks/external-storage.md`, `infra/storage/` | — | Identifies drives by serial/UUID; stops if a drive is not empty; needs typed confirmation before formatting | M |
| 2 | Compose override and env | `infra/docker-compose.storage.yml`, `.env.example` | — | Without `COMPOSE_FILE`, `docker compose config` is unchanged | S |
| 3 | Offline guard | `media.dart`, `bills.dart`, `config.dart` | 2 | With pool unmounted, uploads return 503 and internal disk usage does not change | M |
| 4 | Safe verify / exists | `media.dart` | 3 | A hash whose file is unreadable is not reported as stored | S |
| 5 | DB dumps to the pool, scheduled nightly | `infra/backup/backup.sh`, systemd timer | 2 | Dump appears in `db-backups/`; no copy remains on the internal disk; restore tested | S |
| 6 | **Run on the server** (with you) | runbook | 1-5 | PDF copied off and confirmed; reboot with one drive unplugged still boots | S |

### Phase 2 — Storage views and dedup (M)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 7 | Dedupe on complete + index | `media.dart`, migration 004 | 3 | Two users uploading the same bytes use one file and see separate entries | S |
| 8 | `GET /storage`, `/storage/usage` | new `storage.dart`, `app.dart` | 3 | Numbers match `df` and DB sums; degraded/offline reported | M |
| 9 | `GET /storage/files` | `storage.dart` | 8 | Correct drive per file; others' private items never listed | M |
| 10 | Storage tab: pool, drives, type, member | `server_screen.dart`, new `storage_view.dart`, `api_client.dart` | 8 | All states render | M |
| 11 | Files view | `storage_view.dart` | 9, 10 | Filter by drive and type, paging works | S |

### Host steps (task 6, run with `sudo`)
1. Check CasaOS's own merge-storage setting (`grep -i merge /etc/casaos/local-storage.conf`), then copy a PDF file off `MEDIADRIVE1` and confirm it opens.
2. Remove the drives from CasaOS, stop devmon mounting them, delete the two FAT32 lines in `/etc/fstab`.
3. **Erase** and format both as ext4 (separate, explicit confirmation).
4. Make empty mountpoints immutable (`chattr +i`); add fstab entries with `nofail` and a device timeout; add the mergerfs entry with `allow_other,category.create=mfs,minfreespace=10G,moveonenospc=true` (`allow_other` so the non-root container user can access it).
5. Create markers and folders; give them to the container user's UID.
6. Set `COMPOSE_FILE`, restart the stack, reboot and re-check.

## 8. Testing strategy
- API integration (`services/api/test`): offline guard, verify with a missing file, cross-user dedupe,
  private items in `/storage/files`, chunked upload where temp and final folders are on different drives.
- Widget tests: each Storage state.
- On the server: one drive unplugged (boot and running), a video over 4 GB, a restore from a pool dump.

## 9. Security, performance & ops
- Only HomeOps subfolders are exposed; no raw filesystem path is accepted from the client.
- Per-drive lookup stats files for one page at a time.
- Per-member totals include the size of private uploads, never names.
- Roll back by removing `COMPOSE_FILE` and copying files back.

## 10. Risks
| Risk | Impact | Likelihood | Mitigation |
|---|---|---|---|
| A drive dies: its files are lost (one copy) | High | Medium | Stated choice; suggest an off-site or second copy later |
| Live database stays on one internal disk; its dumps move to the USB pool | Medium | Low | Restore tested in task 5 |
| USB bridges disconnect or report identical serials | Medium | Medium | Identify by filesystem UUID; degraded state in app |
| CasaOS re-mounts or formats the drives from its own UI | High | Medium | Remove them from CasaOS; note in runbook |
| A single file larger than one drive's free space fails even if the pool has room | Low | Low | Clear error; show per-drive free space |
| mergerfs behaviour with an absent branch | Medium | Medium | Verify in task 6 before relying on it |

## 11. Out of scope / suggestions
Second copy of irreplaceable photos; drive health (SMART) alerts; a Telegram/push alert when a drive goes offline.
