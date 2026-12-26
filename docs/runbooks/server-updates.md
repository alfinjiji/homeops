# Updating the server from the app (Server → Updates)

Admins can update HomeOps from **Server → Updates**: the app shows the installed
version, whether a newer one is on the remote, what changed, and one
**Update now** button. It does what you would otherwise type on the server:

```bash
git pull --ff-only && sudo ./infra/host/install.sh && cd infra && docker compose build && docker compose up -d
```

## One-time setup

The API runs in a container and has no rights on the host, so a small root helper
does the work. Install it once, on the server:

```bash
sudo ./infra/host/install.sh
```

This installs `homeops-update` (+ a systemd path unit that wakes it when the app
asks), records which checkout and branch to update, and creates
`/var/lib/homeops/update-requests` (group-writable, like the cleanup requests).
Until it has run, the Updates tab says so and shows this command. After
that, `install.sh` is also re-run by every update, so host-script changes
(like the Docker-cleanup fix) arrive by themselves.

If your `docker-compose.yml` predates this feature, pull and run
`docker compose up -d` once so the API gets the `update-requests` mount.

## What the buttons do

| Button | Action | Effect |
|---|---|---|
| Check now | `check` | `git fetch`, then writes `update-check.json` (versions, commits behind, local changes). Changes nothing. |
| Update now | `apply` | fast-forward to the latest commit → refresh host scripts → `docker compose build` → `up -d` → wait for the API to be healthy → refresh the web app (`infra/web/fetch-web.sh v<version>`, only if the web app is installed; a release that is not published yet is reported, not fatal) |
| Go back to the previous version | `rollback` | reset to the commit the last successful update started from, rebuild, restart |

The app can only name one of these three actions. It never sends a path, a
branch or a command; the helper reads the repository location from
`/usr/local/lib/homeops/update.json`, written by the installer.

### The web app (PWA) is separate

The browser/iPhone app served at `/app/` is a prebuilt download in
`infra/web/dist`, not part of the Docker build. `git pull` and `docker compose up`
never touch it, so it silently stays on whatever version was last fetched. The
update now refreshes it as its last step. If the PWA still looks old after an
update, run `./infra/web/fetch-web.sh` on the server, then close and reopen the
installed PWA (it swaps in the new version on the next launch; Settings → Web app
shows the version it serves).

## Safety

- **Refuses to guess**: uncommitted changes in the checkout, or commits that are
  not on the remote, stop the update before anything moves. The tab shows why.
- **Goes back by itself**: if the build fails, or the API is not healthy after the
  restart, the helper resets to the previous commit, rebuilds and restarts, and
  records `rolled_back`. The app shows "Update failed — went back".
- **Your data stays**: volumes (database, receipts, media) are never touched.
- **One at a time**: a second request while one is running is refused (409). A run
  that never finished (power loss) is marked failed on the next request, and the
  API treats a run "running" for over 4 hours as failed.
- **Audited**: each request is recorded in the household's audit log.
- It runs as root and executes repository code (`install.sh`, the Docker build).
  That is the same trust as running the commands by hand, so only update from a
  remote you trust. Only admins can ask.

## Files in `/var/lib/homeops`

| File | Holds |
|---|---|
| `update-helper.json` | written by the installer: schema, repo path, branch |
| `update-check.json` | latest check |
| `update-status.json` | the run in hand, rewritten after every step (the app polls it; the API restarts mid-update, so the app shows "Reconnecting…") |
| `update-history.json` | the last 10 runs |
| `update-requests/` | the app drops a request here (a UUID file holding `check`, `apply` or `rollback`) |

## On a small machine

The first rebuild on a 2-core, 2 GB server can take 10-30 minutes; the Docker
build cache makes later ones faster (do not clear it right before updating).
The helper allows up to 90 minutes for the build.

## Troubleshooting

- *"The server did not answer"* — the helper is not installed or the path unit
  is off: `sudo ./infra/host/install.sh`, then `systemctl status homeops-update.path`.
- Progress and errors in detail: `journalctl -u homeops-update`.
- Checks fail with a git error — the server cannot reach the remote
  (`git -C <repo> fetch` as root to see why).
