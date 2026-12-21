# Server monitoring and upkeep — Implementation Plan
Status: Approved · Date: 2026-12-21 · Type: Feature
Artifact: https://claude.ai/artifact/48dddStZjEBVLMcAGCWxbE

## 1. Summary
Server → Health shows how full the system drive is, but not what fills it, and offers no way to act. This adds two tabs, **System** (specs, system drive, cleanup) and **Tasks** (processes, services, scheduled jobs, terminal), plus alerts, so routine upkeep can be done from the app.

Cache cleanup frees only a few GB. On the reference server the large wins are unallocated volume space and an oversized swap file. Those are one-time changes, covered by a runbook and pointed out in the app.

## 2. Requirements
### Functional
- FR-1 System tab shows specs: model, CPU, cores, memory, swap, OS, kernel, Docker version, drives, network addresses, uptime.
- FR-2 System tab shows what uses the system drive, by category, with the time of the last scan. Categories add up to the used space.
- FR-3 System tab points out unallocated volume space and an oversized swap file, with the commands to fix each.
- FR-4 Tasks tab lists the top processes by CPU and by memory.
- FR-5 Tasks tab lists system services, failed ones first, with recent log lines for each failed unit.
- FR-6 Tasks tab lists scheduled jobs (systemd timers: last run, result, next run; cron: schedule and program).
- FR-7 Admins can run these cleanups, after seeing what each removes and how much it frees: Docker leftovers, package cache and old kernels, system logs, old snap versions.
- FR-8 Each cleanup reports the space freed and is kept in a history with who ran it.
- FR-9 Alerts go to the reminder inbox and Telegram: system drive nearly full, service or job newly failed, backup failed or overdue, drive health problem, high temperature or memory.
- FR-10 Admins can open a terminal on the server from the app with their SSH username and password, on phone, desktop and the web app, at home and away.

### Non-functional
- NFR-1 Containers stay unprivileged. Root work runs only from root-owned copies of the host scripts.
- NFR-2 The app can request only fixed cleanup action IDs: no paths, arguments or shell through that channel.
- NFR-3 Cleanup never touches user files, HomeOps data, Docker volumes, containers, tagged images or other apps' current data.
- NFR-4 Light on a 2-core, 2 GB server: the drive scan runs every 30 minutes at low CPU and I/O priority.
- NFR-5 SSH passwords and keystrokes are never stored or logged.
- NFR-6 Works from 320 px wide, in light and dark themes.

### Out of scope
Stopping or killing processes or services from the Tasks tab, automatic cleanup, a file browser, Docker volume pruning, SSH key login.

### Assumptions & open questions
- Assumption: members see the System tab read-only. The Tasks tab, cleanup and terminal are admin only.
- Assumption: one server, with the API on the machine it monitors.
- Assumption: thresholds are drive 80% and 90%, temperature 85 °C and memory 92% for 5 minutes, backup overdue after 36 hours.
- Prerequisite for the terminal: sshd must allow password login from the Docker network. The runbook says how to check and enable it.
- (verify) No firewall blocks the Docker bridge from reaching port 22 on the host.

## 3. Architecture
The existing pattern stays: a root script writes JSON, unprivileged containers read it (`infra/host/homeops-hostinfo`, `services/api/bin/agent.dart`).

```mermaid
flowchart LR
  subgraph Host
    R[status script<br/>root, every 1 min] --> S[(system.json)]
    C[scan<br/>root, every 30 min] --> K[(scan.json)]
    Q[(requests/)] --> X[cleanup runner<br/>root, path unit]
    X --> O[(results/)]
    SSH[sshd]
  end
  subgraph Containers
    A[agent] -- processes, every 10 s --> API
    API -- reads --> S & K & O
    API -- writes action ID --> Q
    API -- SSH --> SSH
  end
  App -- HTTPS / WebSocket --> API
```

| Decision | Options considered | Choice | Why |
|---|---|---|---|
| How reports reach the API | agent upload into new tables; API reads files | API reads files from a read-only mount | No tables for data that only matters now; `_backup` already reads host files (`host_health.dart:164`) |
| Where process data lives | `host_samples.extra`; memory | Latest list held in API memory | `extra` is written per 10 s row and copied into 2-year hourly rows (`host_health.dart:85-116`, `258-270`) |
| How cleanup runs | open Docker prune calls; root runner | Root runner started by a systemd path unit | Keeps `haproxy.cfg.template` closed; also covers apt, logs, snaps |
| Terminal | app speaks SSH; API relays | API relays over WebSocket | Works in the web app and away from home through the existing port 443 |
| Terminal privilege | root shell service; SSH login | SSH login to the host's sshd | No new root access; the user's own account and sudo rules apply |

**Permissions on the host.** `install.sh` creates a group with a fixed GID, set in `.env` with a default. `api` gets it through `group_add`.

The host scripts stay optional, so the `/var/lib/homeops` mounts must let the stack start when `install.sh` has never run (no `create_host_path: false`). Docker would then create the folders as `root:root`, so `install.sh` installs a `tmpfiles.d` entry that sets owner and mode, also on folders that already exist.

| Path under `/var/lib/homeops` | Owner and mode | API access |
|---|---|---|
| `status.json` (as today) | root, 0644 | read |
| `system.json`, `scan.json` | root:group, 0640 (they hold log lines) | read |
| `requests/` | root:group, 0730 | write |
| `results/` | root, 0755 | read |

The runner treats `requests/` as hostile: regular files only, opened with `O_NOFOLLOW`, size capped, name must be a UUID, content must be a known action ID. It writes only into directories the containers cannot write to.

The runner removes every entry it finds in `requests/`, rejected ones included (removing a symlink removes only the link). A file left behind would restart the path unit until systemd disables it, and cleanup would stop without any error. After each cleanup it starts a scan, so the drive bar matches the space freed.

`system.json` and `scan.json` carry a `schema` number, so the app can tell that the installed scripts are older than the server.

`homeops-hostinfo.service` has `ProtectSystem=strict` and `ProtectHome=true`, so the scan and the runner are separate units. The scan uses `ProtectHome=read-only`, or home folders would read as empty.

**Cleanup actions** (fixed command lines in the runner):

| ID | Does | Note shown before running |
|---|---|---|
| `docker_leftovers` | `docker builder prune -af`, `docker image prune -f` (untagged only) | The next server rebuild is slower |
| `packages` | `apt-get clean`; purge old `linux-*` kernel packages that `apt-get -s autoremove` lists, never the running one | Lists the packages. Waits for the dpkg lock |
| `logs` | `journalctl --rotate --vacuum-size=200M`; delete rotated files in `/var/log` | Older history is gone |
| `old_snaps` | `snap remove <name> --revision=<n>` for disabled revisions | No rollback to them, including their saved data copy |
| `scan` | start the scan now | — |

## 4. Data / DB design
Existing `reminders` (kind `server`) and `audit_events` are reused.

```mermaid
erDiagram
  server_hosts ||--o{ host_jobs : "cleanup history"
  server_hosts ||--o{ host_alerts : "alert state"
  users ||--o{ host_jobs : requests
```

`006_server_upkeep.sql` (Phase 2)

| Table | Columns |
|---|---|
| `host_jobs` | `id` uuid PK; `host_id` uuid FK null (set null); `action` text not null, checked against the IDs; `status` text: `requested`, `succeeded`, `failed`; `actor_id` uuid FK users; `freed_bytes` bigint null; `detail` text null; `created_at` timestamptz default now; `finished_at` null. Index `(created_at desc)`; unique partial index so only one row per action is `requested`. |
| `host_alerts` | `host_id` uuid FK (cascade); `key` text (`disk_crit`, `unit:<name>`, …); `since` timestamptz; `cleared_at` null. PK `(host_id, key)`. |

`007_terminal.sql` (Phase 3): `terminal_host_keys` (`target` text PK, `fingerprint` text not null, `first_seen_at` timestamptz).

Both migrations only add tables; rollback is dropping them. `host_jobs` keeps the latest 100 rows.

## 5. API / interfaces
Errors use the existing problem format. All routes sit under `case 'server'` in `services/api/lib/src/app.dart`.

| Method and path | Auth | Response | Errors |
|---|---|---|---|
| `GET /server/system` | any user | `{installed, specs, drive:{total, used, categories[], scanned_at}, advice[], cleanup[{id, bytes, items[], note}], jobs[]}` | — |
| `GET /server/tasks` | admin | `{processes[{pid,name,user,cpu_pct,rss_bytes}], services[{name,description,state,sub,log?}], timers[], cron[], updated_at}` | 403 |
| `POST /server/cleanup` `{actions[], confirm:true}` | admin | 202 `{jobs[]}` | 409 already running, 422 unknown action, 503 `host_script_missing` |
| `POST /server/terminal/tickets` | admin | `{ticket, expires_in:30}` | 503 `terminal_disabled`, 429 |
| `GET /server/terminal/socket?ticket=` | ticket | WebSocket | 401, 429 |

- `POST /agent/samples` also accepts `processes` (top 40 by CPU and memory: pid, comm, user, CPU, memory). **No command lines**, which can contain passwords.
- A job with no result after 15 minutes is marked failed, with a hint to run `install.sh`.
- **Terminal messages:** client sends `{type:"login", username, password, cols, rows}`, server answers `ready` or `error`. Then binary frames carry terminal data and text frames carry `resize` and `exit`.
- **Terminal rules:** single-use ticket (a browser cannot set `Authorization` on a WebSocket); SSH target comes only from `TERMINAL_SSH_HOST` / `TERMINAL_SSH_PORT`, never from the client; off while unset; host key pinned on first use; failed logins rate limited (`security.dart:133`); 10-minute idle and 1-hour maximum; admin status rechecked every minute; open and close written to `audit_events`.
- `HomeOpsApp.call` must rethrow `HijackException`, or its catch-all turns the WebSocket upgrade into a 500.

## 6. UI design
**Tabs** (scrollable): Health · **System** · **Tasks** · Services · Usage · Storage. Usage moves back on purpose, to keep the monitoring tabs together. Members do not see Tasks. The system drive row in Health opens System.

**System tab.** Order follows what you act on: drive, cleanup, advice, then specs.
```
System drive                      Scanned 12 min ago  [Scan now]
27 GB of 57 GB used · 28 GB free
[swap███████|docker███|system██|snaps|logs|other|          ]
 ● Swap file 16 GB   ● Docker 6 GB   ● System 3.3 GB  …

Free up space
[x] Docker leftovers                                  1.6 GB  ›
[x] Package cache and old kernels                     0.5 GB  ›
[x] System logs                                       0.4 GB  ›
[ ] Old snap versions                                 0.4 GB  ›
                                   [ Clean selected · 2.5 GB ]
Last cleanup 3 days ago · freed 2.1 GB            [History]

(!) 58 GB of the drive is not in use            [How to fix]
(!) The swap file is much larger than needed    [How to fix]

This server
Model · Processor · Memory · OS · Kernel · Docker · Drives · Network
```
Tapping `›` lists what would be removed. **Clean selected** opens a dialog with that summary; while it runs the rows show progress, then "Freed 2.1 GB".

**Tasks tab**
```
Tasks                                       [>_ Terminal]
(!) 2 units failed
[ Processes | Services | Scheduled ]
Processes:  sort [CPU | Memory]
  database          postgres      2%     180 MB
Services:   [search]
  ● web-server      Failed   ›  (sheet with log lines)
  ● ssh             Running
Scheduled:
  Nightly backup    last OK 02:30 · next 02:30
```

**Terminal** is a full-screen page, so tab swiping and the keyboard do not clash. A login sheet (username, password) comes first. An extra key row gives Esc, Tab, Ctrl, arrows, `|`, `~`, `/`. When the server address is `http://`, the sheet warns that the password crosses the home network unencrypted and suggests the Tailscale address.

**States**

| State | Shown |
|---|---|
| Loading | Existing `LiveBuilder` placeholder; refreshes keep the scroll position |
| Scripts not installed | What is missing, with `sudo ./infra/host/install.sh` |
| Scripts out of date (older `schema`) | "Server scripts are out of date", with the same command |
| Server older than app (404) | "Update the server", with the upgrade commands |
| Health agent off | Processes section explains how to enable it |
| Data older than 5 min | Stale pill and last update time |
| Cleanup failed | Reason on the row, with Retry |
| Terminal disabled or login wrong | How to enable it, or try again |

Clickable prototype: [`design/server-monitoring.html`](../../design/server-monitoring.html).

## 7. Implementation plan
Each phase is one release and is useful on its own.

**Delivery: one task, one PR.** Each task below is one issue and one pull request. Every PR leaves `main` working and passes CI with its own tests. Only the last task of a phase (1.7, 2.6, 3.4) bumps the version, because merging a version bump publishes a release. The spike (3.1) delivers its findings as a short note in `docs/plans/`.

### Phase 1 — See everything (read-only, size L, release 0.6.0)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 1.1 | Specs, services, timers, cron, failed-unit logs into `system.json`; create group | `infra/host/` | — | File holds the section 5 fields and `schema`, mode 0640; stack still starts without it; tests pass | M |
| 1.2 | Drive scan unit: categories including large single files such as swap, cleanup estimates, advice | `infra/host/` | 1.1 | Categories sum to `df` used, remainder as "Other" | M |
| 1.3 | Process collector in the agent | `bin/agent.dart`, `agent_metrics.dart` | — | CPU from two readings; no command lines | S |
| 1.4 | Mounts, `group_add`, `GET /server/system`, `GET /server/tasks` | compose, `app.dart`, new `system.dart` | 1.1–1.3 | Members get 403 on tasks; missing files give `installed:false` | M |
| 1.5 | Models, client, scrollable tabs, System tab | `server_screen.dart`, new `system_view.dart` | 1.4 | FR-1–3 and states; fits 320 px | M |
| 1.6 | Tasks tab | new `tasks_view.dart` | 1.4 | FR-4–6; hidden for members | M |
| 1.7 | Runbook (including volume and swap), version bump | `docs/runbooks/`, `pubspec.yaml` | 1.5, 1.6 | Upgrade steps work on the real server | S |

### Phase 2 — Act and be told (size M–L, release 0.7.0)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 2.1 | Migration 006 | `migrations/` | Phase 1 | Applies to a live database | S |
| 2.2 | Cleanup runner and path unit | `infra/host/` | Phase 1 | Unknown IDs, symlinks and oversized files refused and removed from `requests/`; freed bytes reported; scan started | M |
| 2.3 | `POST /server/cleanup`, job tracking, audit | `system.dart`, compose | 2.1, 2.2 | Admin only; second request gets 409 | M |
| 2.4 | Cleanup card, confirm, result, history | `system_view.dart` | 2.3 | FR-7, FR-8 | M |
| 2.5 | Alerts in the 1-minute tick | `workers.dart`, new `host_alerts.dart` | 2.1 | One alert per episode, closed on recovery; units already failed at first run stay quiet | M |
| 2.6 | Runbook, version bump | docs, `pubspec.yaml` | 2.4, 2.5 | Real cleanup verified on the server | S |

### Phase 3 — Terminal (size M, release 0.8.0)
| # | Task | Files/areas | Depends on | Acceptance criteria | Size |
|---|---|---|---|---|---|
| 3.1 | Spike: `dartssh2` 4.5.0 in the Docker build; `xterm` 4.0.0 (last released Feb 2024) with Flutter 3.47, where the `flutter/material.dart` it imports is deprecated and the app uses `material_ui`, so check its theming and selection; WebSocket through tunnel, Tailscale and Safari under the current CSP | throwaway | — | Go or no-go, with a named replacement if a package fails | S |
| 3.2 | Migration 007, ticket, SSH relay behind an interface with a fake, limits, audit; raise the API's `sdk` constraint to `^3.5.0` for `shelf_web_socket` 3.0.0 | `terminal.dart`, `app.dart`, `pubspec.yaml` | 3.1 | Section 5 terminal rules hold | M |
| 3.3 | Terminal page and key row | new `terminal_screen.dart` | 3.2 | Works on Android, desktop, iPhone web app, at home and away; the native socket sends `extraHeaders`, or the tunnel proxy answers 403 | M |
| 3.4 | `extra_hosts`, `.env.example`, runbook (use tmux for long jobs), version bump | infra, docs | 3.3 | Disabled until configured | S |

## 8. Testing strategy
| Requirements | Tests |
|---|---|
| FR-1–3, 5, 6 | Python unit tests with mocked command output, beside `infra/host/test_hostinfo.py`; API tests with fixture files, including missing and corrupt ones; widget tests per state |
| FR-4 | Parser tests with `/proc` fixtures, including names with spaces and parentheses, and processes that exit mid-read |
| FR-7, 8 | Runner tests: exact command line per ID, symlink and traversal attempts, running kernel never purged, dpkg lock held; API integration tests; dialog widget test |
| FR-9 | Alert tests: threshold hysteresis, first-run baseline, recovery, no repeat after "done" |
| FR-10 | API tests with the fake SSH: ticket reuse and expiry, non-admin, rate limit, timeouts, no password in logs |

Update the taps on the Services tab in `widget_test.dart:223` and `flows_test.dart:337` for the scrollable tab bar.

Manual on the server: each cleanup once, a reboot, and the terminal from a phone on mobile data.

## 9. Security, performance & ops
- **The terminal is the main new risk.** Someone with an admin app session and the SSH password has that account's full access, including sudo. It stays off until configured.
- A compromised API could capture SSH passwords as they pass through, and could queue the fixed cleanups.
- Reminders go to every household member (`workers.dart`, delivery step), so alert text names the unit and never includes log lines.
- **Upgrade, each phase:** `git pull`, `docker compose up -d --build`, `sudo ./infra/host/install.sh`, `./web/fetch-web.sh`.
- **Rollback:** check out the previous release and repeat. `install.sh --remove` also removes the new units. Unset `TERMINAL_SSH_HOST` to turn the terminal off.

**One-time space changes (runbook text, run by hand after a backup)**
```bash
# 1. Give the system volume the rest of the drive. Check free space first: sudo vgs
#    Hard to undo: an ext4 volume cannot be shrunk while in use.
sudo lvextend -l +100%FREE -r "$(findmnt -no SOURCE /)"

# 2. Shrink the swap file, keeping swap available throughout
sudo fallocate -l 4G /swap.new && sudo chmod 600 /swap.new && sudo mkswap /swap.new && sudo swapon /swap.new
sudo swapoff /swap.img
sudo rm /swap.img && sudo fallocate -l 4G /swap.img && sudo chmod 600 /swap.img
sudo mkswap /swap.img && sudo swapon /swap.img
sudo swapoff /swap.new && sudo rm /swap.new

# 3. Cap the system journal, so it does not grow back after a cleanup
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\n' | sudo tee /etc/systemd/journald.conf.d/homeops.conf
sudo systemctl restart systemd-journald
```

## 10. Risks
| Risk | Impact | Likelihood | Mitigation |
|---|---|---|---|
| Terminal account taken over | Full server control | Low | Off by default, admin and SSH login, rate limit, audit, warn on plain HTTP |
| `xterm` does not work with current Flutter | Phase 3 delayed | Medium | Spike 3.1 first |
| Cleanup removes something needed | Broken app or boot | Low | Fixed commands, preview, running kernel protected, no volumes |
| Root runner flaw | Root access from a container | Low | Strict input checks, tests, root-owned copy |
| Scan slows the server | Sluggish app | Low | 30-minute cadence, low priority, timeout |
| Alert noise, or a drive already reporting problems | Ignored alerts | Medium | Baseline for failed units, hysteresis. A bad drive alerts at once, which is intended |

## 11. Out of scope / suggestions
- Show pending OS updates and "restart required" on the System tab (small, useful addition).
- Mute alerts for a chosen unit.
- Restart listed system services from the Tasks tab.
- Weekly automatic cleanup, once manual cleanup has proved safe.
