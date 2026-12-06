#!/bin/sh
# Restore a HomeOps dump into the running db service. Destructive to current
# data — the backup script is not a substitute for stopping writes first.
# Usage (inside the backup profile, dump path in /backups). The backup
# service entrypoint is backup.sh, so override it explicitly:
#   docker compose --profile backup run --rm --entrypoint sh backup /scripts/restore.sh homeops-20260101-020000.dump
set -eu
FILE="${1:?usage: restore.sh <dump-file-in-/backups>}"
case "${FILE}" in
  /backups/*) ;;
  *) FILE="/backups/${FILE}" ;;
esac
if [ ! -f "${FILE}" ]; then
  echo "no such dump: ${FILE}" >&2
  ls -la /backups >&2 || true
  exit 1
fi
echo "restoring ${FILE} into ${PGDATABASE:-homeops} (existing objects dropped)"
pg_restore --clean --if-exists --no-owner --dbname="${PGDATABASE:-homeops}" "${FILE}"
echo "restore complete"
