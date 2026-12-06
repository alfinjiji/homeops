#!/bin/sh
# Nightly HomeOps DB dump (task 1.12). Run via:
#   docker compose --profile backup run --rm backup
# Produces /backups/homeops-<ts>.dump (and .age when AGE_PUBLIC_KEY + age
# binary are available), copies to /backups-host, prunes older than retention.
set -eu
TS=$(date +%Y%m%d-%H%M%S)
OUT="/backups/homeops-${TS}.dump"
echo "dumping ${PGDATABASE:-homeops} -> ${OUT}"
pg_dump -Fc -f "${OUT}"

if [ -n "${AGE_PUBLIC_KEY:-}" ] && command -v age >/dev/null 2>&1; then
  age -r "${AGE_PUBLIC_KEY}" -o "${OUT}.age" "${OUT}"
  echo "encrypted -> ${OUT}.age"
fi

mkdir -p /backups-host
cp "${OUT}" /backups-host/ 2>/dev/null || true
cp "${OUT}.age" /backups-host/ 2>/dev/null || true

RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
echo "pruning dumps older than ${RETENTION_DAYS} days"
find /backups /backups-host -name 'homeops-*.dump*' -type f -mtime +"${RETENTION_DAYS}" -delete 2>/dev/null || true
echo "backup done: ${OUT}"
ls -la /backups | tail -5
