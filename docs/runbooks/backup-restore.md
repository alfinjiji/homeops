# Backup & restore runbook (task 1.12)

HomeOps state lives in PostgreSQL (`pgdata` volume) plus receipt files
(`receipts` volume, Phase 3). The DB dump is the critical backup.

## Nightly backup

```bash
cd infra
docker compose --profile backup run --rm backup
```

- Writes `homeops-<timestamp>.dump` to the `backups` volume and copies it to
  `BACKUPS_HOST_DIR` (mount a NAS/second disk there — a dump on the same disk
  as `pgdata` does not survive disk death).
- Set `AGE_PUBLIC_KEY` in `infra/.env` and install `age` in the backup image
  to also produce `.age` encrypted dumps (key setup is operator-side; without
  the `age` binary dumps stay plain `.dump` — treat them as secrets).
- Prunes dumps older than `BACKUP_RETENTION_DAYS` (default 14).
- Schedule with host cron/systemd timer daily, e.g.:
  `0 2 * * * cd /path/to/homeops/infra && docker compose --profile backup run --rm backup`

## Restore drill (do this after first deploy, then each release)

```bash
cd infra
docker compose --profile backup run --rm backup   # ensure a fresh dump exists
docker compose --profile backup run --rm --entrypoint sh backup /scripts/restore.sh <dump-file>
docker compose exec api wget -qO- http://127.0.0.1:8080/health   # or via Caddy
# Log in to the app and confirm bills/grocery data is present.
```

`restore.sh` uses `pg_restore --clean --if-exists`: it drops existing objects
first. Stop the API (`docker compose stop api`) before a real restore so no
in-flight writes race it.

## Upgrade / rollback

1. Take a dump (above).
2. `git pull` (or check out the release), `docker compose build api`,
   `docker compose up -d` — migrations run on API boot (additive-only).
3. Verify `/health` and log in.
4. Rollback: check out the previous release, rebuild, `up -d`. If the new
   release's migration changed data destructively (policy says it must not),
   restore the pre-upgrade dump instead.

## Secrets

`infra/.env` (mode 600) holds DB password, JWT secret, Telegram token, and
bootstrap password. It is git-ignored. Losing `JWT_SECRET` forces all users
to log in again; losing the DB password requires resetting it on the `db`
service before the API can connect.
