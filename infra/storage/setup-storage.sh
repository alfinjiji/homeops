#!/usr/bin/env bash
# Prepares drives as the HomeOps external storage pool (docs/runbooks/external-storage.md).
#
#   sudo ./setup-storage.sh /dev/disk/by-uuid/XXXX-XXXX [...]          # dry run
#   sudo ./setup-storage.sh --apply /dev/disk/by-uuid/XXXX-XXXX [...]  # do it
#
# --apply ERASES the given partitions. It refuses system disks, partitions that
# hold files, and mounted partitions, and asks you to type each one's name.
set -euo pipefail

ROOT="${STORAGE_HOST_DIR:-/mnt/homeops}"
FSTAB="${FSTAB:-/etc/fstab}"
API_CONTAINER="${API_CONTAINER:-infra-api-1}"
apply=0
owner=""
devices=()

die() { echo "error: $*" >&2; exit 1; }
run() { if ((apply)); then "$@"; else echo "  would run: $*"; fi; }
append_fstab() { if ((apply)); then echo "$1" >>"$FSTAB"; else echo "  would add to $FSTAB: $1"; fi; }

while (($#)); do
  case "$1" in
    --apply) apply=1 ;;
    --owner) owner="${2:-}"; shift ;;
    -*) die "unknown option $1" ;;
    *) devices+=("$1") ;;
  esac
  shift
done
((${#devices[@]} > 0)) || die "usage: setup-storage.sh [--apply] [--owner uid:gid] PARTITION..."

for cmd in lsblk blkid findmnt mkfs.ext4 mergerfs chattr mount umount; do
  command -v "$cmd" >/dev/null || die "$cmd is not installed"
done
((EUID == 0)) || die "run with sudo (needed to look inside the drives, even for a dry run)"

# The physical disk(s) underneath a partition or volume.
disks_of() { lsblk -nslo NAME,TYPE "$1" | awk '$2 == "disk" { print $1 }'; }

system_disks=""
for m in / /boot /boot/efi; do
  src=$(findmnt -nro SOURCE "$m" 2>/dev/null) || continue
  system_disks+=" $(disks_of "${src%%[*}" | tr '\n' ' ')"
done
while read -r src _; do
  [[ $src == /dev/* ]] && system_disks+=" $(disks_of "$src" | tr '\n' ' ')"
done </proc/swaps
[[ -n ${system_disks// /} ]] || die "could not work out which disk holds the system"

if grep -qE "[[:space:]]${ROOT}/(disk[0-9]+|pool)[[:space:]]" "$FSTAB"; then
  die "$FSTAB already has entries under $ROOT; this server looks set up"
fi

tmp=""
cleanup() {
  if [[ -n $tmp ]]; then
    umount "$tmp" 2>/dev/null || true
    rmdir "$tmp" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# Every partition is checked before anything changes.
parts=()
for dev in "${devices[@]}"; do
  [[ -b $dev ]] || die "$dev is not a block device"
  part=$(readlink -f "$dev")
  [[ $(lsblk -dno TYPE "$part") == part ]] || die "$dev is not a partition"
  for p in ${parts[@]+"${parts[@]}"}; do
    [[ $p != "$part" ]] || die "$dev was given twice"
  done
  for d in $(disks_of "$part"); do
    [[ " $system_disks " != *" $d "* ]] || die "$dev is on the system disk ($d); refusing"
  done

  dir=$(findmnt -nro TARGET --source "$part" | head -n 1 || true)
  mounted=$dir
  if [[ -z $dir && -n $(blkid -s TYPE -o value "$part" || true) ]]; then
    tmp=$(mktemp -d)
    mount -o ro "$part" "$tmp" || die "cannot mount $dev to check that it is empty"
    dir=$tmp
  fi
  if [[ -n $dir ]]; then
    found=$(find "$dir" -mindepth 1 -maxdepth 1 ! -name lost+found ! -name 'System Volume Information' ! -name '.Trash-*') ||
      die "cannot list $dev"
    [[ -z $found ]] || die "$dev is not empty. Copy these off and delete them first:
$found"
  fi
  cleanup
  tmp=""
  if [[ -n $mounted ]]; then
    ((!apply)) || die "$dev is mounted at $mounted. Remove it from CasaOS and unmount it first."
    echo "note: $dev is mounted at $mounted; unmount it before --apply"
  fi
  parts+=("$part")
done

if [[ -z $owner ]]; then
  owner="$(docker exec "$API_CONTAINER" id -u):$(docker exec "$API_CONTAINER" id -g)" ||
    die "cannot ask $API_CONTAINER for its user; start HomeOps or pass --owner uid:gid"
fi
[[ $owner =~ ^[0-9]+:[0-9]+$ ]] || die "--owner must be uid:gid, got '$owner'"

echo "Pool at $ROOT/pool, files owned by $owner"
for i in "${!parts[@]}"; do
  echo "  disk$((i + 1)): ${devices[i]} -> ${parts[i]} $(lsblk -dno SIZE,FSTYPE,LABEL "${parts[i]}")"
done

if ((apply)); then
  echo "The partitions above will be ERASED."
  for part in "${parts[@]}"; do
    name=$(basename "$part")
    read -r -p "Type ERASE $name to continue: " answer
    [[ $answer == "ERASE $name" ]] || die "not confirmed; nothing was changed"
  done
  cp -p "$FSTAB" "$FSTAB.before-homeops-$(date +%Y%m%d-%H%M%S)"
else
  echo "DRY RUN: nothing will be changed."
fi

branches=""
after=""
for i in "${!parts[@]}"; do
  id="disk$((i + 1))"
  part=${parts[i]}
  mp="$ROOT/$id"
  old=$(blkid -s UUID -o value "$part" || true)
  run mkfs.ext4 -q -F -L "homeops-$id" "$part"
  if ((apply)); then uuid=$(blkid -s UUID -o value "$part"); else uuid="<new-uuid>"; fi
  if [[ -n $old ]]; then
    run sed -i -E "s@^(UUID=$old|/dev/disk/by-uuid/$old)[[:space:]]@# replaced by homeops: &@" "$FSTAB"
  fi
  run mkdir -p "$mp"
  # Immutable while unmounted: nothing can be written here on the system disk.
  run chattr +i "$mp"
  append_fstab "UUID=$uuid $mp ext4 defaults,nofail,x-systemd.device-timeout=10s 0 2"
  run mount "$mp"
  run mkdir -p "$mp/homeops/media" "$mp/homeops/receipts" "$mp/homeops/db-backups"
  # Markers go on every drive, so the pool is still recognised with one missing.
  run touch "$mp/homeops/.pool" "$mp/homeops/.disk-$id"
  run chown -R "$owner" "$mp/homeops"
  run chmod 750 "$mp/homeops/db-backups"
  branches+="${branches:+:}$mp/homeops"
  after+=",x-systemd.after=$mp"
done

run mkdir -p "$ROOT/pool"
run chattr +i "$ROOT/pool"
# mergerfs rejects "nofail". wanted-by keeps a failed pool mount from blocking boot.
append_fstab "$branches $ROOT/pool fuse.mergerfs allow_other,use_ino,category.create=mfs,minfreespace=10G,moveonenospc=true,fsname=homeops,x-systemd.wanted-by=local-fs.target$after 0 0"
run systemctl daemon-reload
run mount "$ROOT/pool"

if ((apply)); then
  echo "Done. Next: enable docker-compose.storage.yml (see the runbook)."
else
  echo "Dry run finished. Re-run with --apply to make these changes."
fi
