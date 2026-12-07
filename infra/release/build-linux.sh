#!/bin/sh
# Build the Linux desktop release bundle and package it with a checksum.
# Usage: infra/release/build-linux.sh [output-dir]
# Env overrides: FLUTTER (default: flutter from PATH), BUNDLE_DIR (skip build,
# package an existing bundle directory — used to test packaging logic).
set -eu
REPO_ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/../.." && pwd)
OUT_DIR="${1:-${REPO_ROOT}/dist}"
FLUTTER="${FLUTTER:-flutter}"
mkdir -p "${OUT_DIR}"

if [ -n "${BUNDLE_DIR:-}" ]; then
  echo "packaging existing bundle: ${BUNDLE_DIR}"
else
  BUNDLE_DIR="${REPO_ROOT}/apps/homeops/build/linux/x64/release/bundle"
  echo "building Linux release (requires clang/cmake/ninja/libgtk-3-dev/libsecret-1-dev)..."
  (cd "${REPO_ROOT}/apps/homeops" && "${FLUTTER}" pub get && "${FLUTTER}" build linux --release)
fi

[ -d "${BUNDLE_DIR}" ] || { echo "bundle directory not found: ${BUNDLE_DIR}" >&2; exit 1; }
ARCHIVE="${OUT_DIR}/homeops-linux-x64.tar.gz"
echo "creating ${ARCHIVE}"
tar -czf "${ARCHIVE}" -C "$(dirname "${BUNDLE_DIR}")" "$(basename "${BUNDLE_DIR}")"
if command -v sha256sum >/dev/null 2>&1; then
  (cd "${OUT_DIR}" && sha256sum "$(basename "${ARCHIVE}")" > homeops-linux-x64.tar.gz.sha256)
  echo "checksum: ${OUT_DIR}/homeops-linux-x64.tar.gz.sha256"
fi
ls -la "${OUT_DIR}"
echo "done: ${ARCHIVE}"
