#!/bin/sh
# Build the HomeOps Linux client .deb installer (task: principal-engineer
# release automation). Layout:
#   /opt/homeops/                 Flutter release bundle
#   /usr/bin/homeops              launcher -> /opt/homeops/homeops
#   /usr/share/applications/      desktop entry
#   /usr/share/icons/.../apps/    app icon (scalable SVG)
#   /usr/share/doc/homeops/       README + copyright
# Usage: infra/release/build-deb.sh [output-dir]
# Env:   VERSION (default: from apps/homeops/pubspec.yaml, e.g. 0.1.0+1 ->
#        Debian version 0.1.0-1), ARCH (default amd64),
#        BUNDLE_DIR (existing bundle to package instead of building),
#        FLUTTER (default: flutter from PATH)
# Unsigned for v0.1.0: `sudo apt install ./homeops_<ver>_amd64.deb` works
# locally; GPG apt-repository signing is a follow-up once a signing key exists.
set -eu
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)
OUT_DIR="${1:-${REPO_ROOT}/dist}"
FLUTTER="${FLUTTER:-flutter}"
ARCH="${ARCH:-amd64}"

if [ -z "${VERSION:-}" ]; then
  VERSION=$(grep '^version:' "${REPO_ROOT}/apps/homeops/pubspec.yaml" | head -1 \
    | sed 's/^version:[[:space:]]*//' | tr -d '\r' | tr -d ' ')
fi
UPSTREAM="${VERSION%%+*}"
BUILD="${VERSION##*+}"
[ "${BUILD}" = "${VERSION}" ] && BUILD=1
DEB_VERSION="${UPSTREAM}-${BUILD}"
echo "HomeOps ${VERSION} -> deb ${DEB_VERSION} (${ARCH})"

if [ -z "${BUNDLE_DIR:-}" ]; then
  BUNDLE_DIR="${REPO_ROOT}/apps/homeops/build/linux/x64/release/bundle"
  echo "building Linux release (requires clang/cmake/ninja/libgtk-3-dev/libsecret-1-dev)..."
  (cd "${REPO_ROOT}/apps/homeops" && "${FLUTTER}" pub get && "${FLUTTER}" build linux --release)
fi
[ -d "${BUNDLE_DIR}" ] || { echo "bundle directory not found: ${BUNDLE_DIR}" >&2; exit 1; }
[ -x "${BUNDLE_DIR}/homeops" ] || { echo "bundle executable missing: ${BUNDLE_DIR}/homeops" >&2; exit 1; }

STAGE=$(mktemp -d)
trap 'rm -rf "${STAGE}"' EXIT INT TERM

mkdir -p "${STAGE}/opt/homeops" \
         "${STAGE}/usr/bin" \
         "${STAGE}/usr/share/applications" \
         "${STAGE}/usr/share/icons/hicolor/scalable/apps" \
         "${STAGE}/usr/share/doc/homeops" \
         "${STAGE}/DEBIAN"

cp -a "${BUNDLE_DIR}/." "${STAGE}/opt/homeops/"
printf '#!/bin/sh\nexec /opt/homeops/homeops "$@"\n' > "${STAGE}/usr/bin/homeops"
chmod 755 "${STAGE}/usr/bin/homeops" "${STAGE}/opt/homeops/homeops"
cp "${SCRIPT_DIR}/assets/homeops.desktop" "${STAGE}/usr/share/applications/app.homeops.homeops.desktop"
cp "${SCRIPT_DIR}/assets/homeops.svg" "${STAGE}/usr/share/icons/hicolor/scalable/apps/homeops.svg"
cp "${REPO_ROOT}/README.md" "${STAGE}/usr/share/doc/homeops/README.md"
cat > "${STAGE}/usr/share/doc/homeops/copyright" <<'EOF'
Format: https://www.debian.org/doc/packaging-manuals/copyright-format/1.0/
Upstream-Name: HomeOps
Source: https://github.com/alfinjiji/homeops

Files: *
Copyright: HomeOps contributors
License: All rights reserved
 HomeOps is self-hosted household software. No license grant is made by this
 package; see the upstream repository for terms.
EOF

INSTALLED_SIZE=$(du -sk "${STAGE}" | cut -f1)
cat > "${STAGE}/DEBIAN/control" <<EOF
Package: homeops
Version: ${DEB_VERSION}
Architecture: ${ARCH}
Maintainer: HomeOps contributors
Installed-Size: ${INSTALLED_SIZE}
Depends: libgtk-3-0, libsecret-1-0, libglib2.0-0, libstdc++6
Recommends: zenity | kdialog
Section: utils
Priority: optional
Description: HomeOps — home server and household ops client
 Self-hosted app for your home server: bills (electricity, waste, internet)
 with last-paid history, reminders, notes, and grocery stock with low-stock
 and expiry alerts. Connects to a HomeOps server over LAN/VPN.
EOF

(cd "${STAGE}" && find . -path ./DEBIAN -prune -o -type f -print \
  | sed 's|^\./||' | sort | xargs md5sum) > "${STAGE}/DEBIAN/md5sums"

mkdir -p "${OUT_DIR}"
DEB_FILE="${OUT_DIR}/homeops_${DEB_VERSION}_${ARCH}.deb"
dpkg-deb --build --root-owner-group "${STAGE}" "${DEB_FILE}"
if command -v sha256sum >/dev/null 2>&1; then
  (cd "${OUT_DIR}" && sha256sum "$(basename "${DEB_FILE}")" > "$(basename "${DEB_FILE}").sha256")
fi
echo "--- package info ---"
dpkg-deb -I "${DEB_FILE}" | head -20
echo "done: ${DEB_FILE}"
