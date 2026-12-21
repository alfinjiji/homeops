#!/usr/bin/env bash
# Installs the host status collector used by Server → Health: drive health,
# processor power, backup and remote-access status. Optional.
#
#   sudo ./install.sh             # install or update
#   sudo ./install.sh --remove
#
# The script is copied to a root-owned folder, so changes to this repository
# never run as root until you run this again.
set -euo pipefail
((EUID == 0)) || { echo "run with sudo" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)

if [[ ${1:-} == --remove ]]; then
  systemctl disable --now homeops-hostinfo.timer 2>/dev/null || true
  rm -f /etc/systemd/system/homeops-hostinfo.{service,timer}
  rm -rf /usr/local/lib/homeops /var/lib/homeops
  systemctl daemon-reload
  echo "Removed."
  exit 0
fi

command -v smartctl >/dev/null || echo "note: install smartmontools for drive health (sudo apt install smartmontools)"
install -d -m 755 /usr/local/lib/homeops
install -m 755 "$here/homeops-hostinfo" /usr/local/lib/homeops/
install -m 644 "$here/homeops-hostinfo.service" "$here/homeops-hostinfo.timer" /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now homeops-hostinfo.timer
systemctl start homeops-hostinfo.service
echo "Installed. Status is written to /var/lib/homeops/status.json every minute."
