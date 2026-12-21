#!/bin/sh
# Nightly HomeOps DB dump (task 1.12). Run via:
#   docker compose --profile backup run --rm backup
# Produces /backups/homeops-<ts>.dump (and .age when AGE_PUBLIC_KEY + age
# binary are available), copies to /backups-host, prunes older than retention.
set -eu
TS=$(date +%Y%m%d-%H%M%S)
# With external storage (docker-compose.storage.yml) BACKUP_DIR is on the pool
# and nothing is kept on the internal disk.
DIR="${BACKUP_DIR:-/backups}"
if [ -n "${BACKUP_MARKER:-}" ] && [ ! -f "${BACKUP_MARKER}" ]; then
  echo "external storage is offline; no backup written" >&2
  exit 1
fi
if [ -n "${BACKUP_DIR:-}" ]; then
  umask 077
  mkdir -p "${DIR}"
fi
OUT="${DIR}/homeops-${TS}.dump"
echo "dumping ${PGDATABASE:-homeops} -> ${OUT}"
pg_dump -Fc -f "${OUT}"

if [ -n "${AGE_PUBLIC_KEY:-}" ] && command -v age >/dev/null 2>&1; then
  age -r "${AGE_PUBLIC_KEY}" -o "${OUT}.age" "${OUT}"
  echo "encrypted -> ${OUT}.age"
fi

PRUNE="${DIR}"
if [ -z "${BACKUP_DIR:-}" ]; then
  mkdir -p /backups-host
  cp "${OUT}" /backups-host/ 2>/dev/null || true
  cp "${OUT}.age" /backups-host/ 2>/dev/null || true
  PRUNE="/backups /backups-host"
fi

RETENTION_DAYS="${BACKUP_RETENTION_DAYS:-14}"
echo "pruning dumps older than ${RETENTION_DAYS} days"
# shellcheck disable=SC2086 # PRUNE is a list of fixed paths
find ${PRUNE} -name 'homeops-*.dump*' -type f -mtime +"${RETENTION_DAYS}" -delete 2>/dev/null || true
echo "backup done: ${OUT}"
# shellcheck disable=SC2012 # listing for the log only
ls -la "${DIR}" | tail -5
