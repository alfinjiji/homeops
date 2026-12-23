#!/usr/bin/env bash
# Installs the host scripts behind the app's Server screen: drive health, power,
# backup and remote-access status (Health), and specs, services, scheduled jobs
# and drive use (System and Tasks). Optional.
#
#   sudo ./install.sh             # install or update
#   sudo ./install.sh --remove
#
# The scripts are copied to a root-owned folder, so changes to this repository
# never run as root until you run this again.
set -euo pipefail
((EUID == 0)) || { echo "run with sudo" >&2; exit 1; }
here=$(cd "$(dirname "$0")" && pwd)

group=homeops-read
# The API container joins this group to read the reports. If you change it, set
# HOMEOPS_GID to the same number in infra/.env.
gid=${HOMEOPS_GID:-7420}
services=(homeops-hostinfo homeops-report homeops-scan homeops-clean homeops-update)  # removed by --remove
timers=(homeops-hostinfo.timer homeops-report.timer homeops-scan.timer)

if [[ ${1:-} == --remove ]]; then
  systemctl disable --now "${timers[@]}" homeops-clean.path homeops-update.path 2>/dev/null || true
  for s in "${services[@]}"; do
    rm -f "/etc/systemd/system/$s".{service,timer,path}
  done
  rm -f /etc/tmpfiles.d/homeops.conf
  rm -rf /usr/local/lib/homeops /var/lib/homeops
  groupdel "$group" 2>/dev/null || true
  systemctl daemon-reload
  echo "Removed."
  exit 0
fi

command -v smartctl >/dev/null || echo "note: install smartmontools for drive health (sudo apt install smartmontools)"

if ! getent group "$group" >/dev/null; then
  groupadd --system --gid "$gid" "$group"
elif [[ $(getent group "$group" | cut -d: -f3) != "$gid" ]]; then
  groupmod --gid "$gid" "$group"
fi

# Requests: the API's group may add files but not list or read them.
# Results: readable by everyone, written only by root.
cat > /etc/tmpfiles.d/homeops.conf <<CONF
d /var/lib/homeops 0755 root root -
d /var/lib/homeops/requests 0730 root $group -
d /var/lib/homeops/results 0755 root root -
d /var/lib/homeops/update-requests 0730 root $group -
CONF
systemd-tmpfiles --create /etc/tmpfiles.d/homeops.conf

install -d -m 755 /usr/local/lib/homeops
install -m 755 "$here/homeops-hostinfo" "$here/homeops-upkeep" "$here/homeops-update" /usr/local/lib/homeops/

# Where the repository lives, so the app's "Update" button knows what to pull.
# $here is <repo>/infra/host; remote and branch are whatever it tracks now.
repo=$(cd "$here/../.." && pwd)
if [[ -d $repo/.git ]]; then
  branch=$(git -c safe.directory="$repo" -C "$repo" rev-parse --abbrev-ref HEAD 2>/dev/null || echo main)
  [[ $branch == HEAD ]] && branch=main
  printf '{"repo": "%s", "branch": "%s", "remote": "origin"}\n' "$repo" "$branch" \
    > /usr/local/lib/homeops/update.json
  chmod 644 /usr/local/lib/homeops/update.json
  # Tells the app the updater is installed, and which folder and branch it uses.
  printf '{"schema": 1, "repo": "%s", "branch": "%s"}\n' "$repo" "$branch" > /var/lib/homeops/update-helper.json
  chmod 644 /var/lib/homeops/update-helper.json
else
  echo "note: $repo is not a git checkout, so updating from the app is off"
fi
for s in homeops-hostinfo homeops-report homeops-scan; do
  install -m 644 "$here/$s".{service,timer} /etc/systemd/system/
done
install -m 644 "$here"/homeops-clean.{service,path} "$here"/homeops-update.{service,path} \
  /etc/systemd/system/
systemctl daemon-reload
systemctl enable --now "${timers[@]}" homeops-clean.path homeops-update.path
for s in homeops-hostinfo homeops-report homeops-scan; do
  # The drive scan can take minutes; do not wait for it.
  systemctl start --no-block "$s.service"
done
echo "Installed. Reports are written to /var/lib/homeops."
