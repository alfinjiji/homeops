# External storage pool

Keeps photos, videos, receipts and database dumps on attached drives, combined
into one with [mergerfs](https://github.com/trapexit/mergerfs). The live
database stays on the server's internal disk. Optional: without it nothing
changes.

**Know before you start**

* Setting up **erases** the drives.
* There is **one copy** of each file. If a drive dies, the files on it are lost.
* The drives must not be managed by anything else (CasaOS, devmon, a file share).

## Layout

| Path | Contents |
|---|---|
| `/mnt/homeops/disk1`, `disk2` | one ext4 drive each; `homeops/` is its part of the pool |
| `/mnt/homeops/pool` | the combined view: `media/`, `receipts/`, `db-backups/` |

Marker files (`homeops/.pool`, `homeops/.disk-diskN`) tell the API what is
really mounted. The empty mountpoints are made immutable, so nothing can be
written to the system disk when a drive is absent.

## Set up

Run on the server. Upgrade HomeOps first (`git pull`), with the stack running
so the script can read which user the API runs as.

1. **Find the drives** and note each partition's UUID:
   ```bash
   lsblk -o NAME,SIZE,FSTYPE,LABEL,UUID,MOUNTPOINTS,SERIAL
   ```
   Use `/dev/disk/by-uuid/<UUID>` below. Avoid `by-id` names: two USB adapters
   can report the same serial, and the names then point at only one drive.
   Check the kernel log too, and do not use a drive with read errors:
   `journalctl -k | grep -iE "I/O error|medium error"`.
2. **Copy every file off the drives** to another computer, check the copies
   open, then delete the originals. The script refuses drives that hold files.
3. **Release the drives.** In CasaOS, remove them from Storage and check that
   "merge storage" is not using them
   (`grep -i merge /etc/casaos/local-storage.conf`). Stop devmon from mounting
   them again (this also stops it auto-mounting other USB drives), then unmount:
   ```bash
   sudo systemctl disable --now devmon@devmon
   sudo umount /media/devmon/<NAME>    # each drive
   ```
4. **Install mergerfs** if needed: `sudo apt install mergerfs`.
5. **Dry run**, and read what it says it will do:
   ```bash
   cd ~/homeops/infra/storage
   sudo ./setup-storage.sh /dev/disk/by-uuid/<first> /dev/disk/by-uuid/<second>
   ```
   One drive also works; pass only that one. Check that each line shows the
   size and label you expect.
6. **Apply.** This erases the drives; it asks you to type each one's name.
   ```bash
   sudo ./setup-storage.sh --apply /dev/disk/by-uuid/<first> /dev/disk/by-uuid/<second>
   ```
   `/etc/fstab` is backed up next to itself first. Old `fstab` lines for drives
   you did **not** pass stay as they are: add `nofail` or comment them out, or a
   missing drive can stop the server booting.
7. **Turn it on** in `infra/.env`, then restart:
   ```ini
   COMPOSE_FILE=docker-compose.yml:docker-compose.storage.yml
   # with one drive only (the default is disk1,disk2):
   # STORAGE_DISKS=disk1
   ```
   ```bash
   cd ~/homeops/infra && docker compose up -d --build
   ```
8. **Check:** in the app, **Server → Storage** shows both drives online.

Files uploaded before this step stay in the old Docker volumes and will show as
missing. Copy them across first if there are any:

```bash
docker run --rm -v infra_media:/from:ro -v /mnt/homeops/pool/media:/to alpine cp -a /from/. /to/
docker run --rm -v infra_receipts:/from:ro -v /mnt/homeops/pool/receipts:/to alpine cp -a /from/. /to/
```

Copied media keeps working only if its path is updated:

```bash
docker exec infra-db-1 psql -U homeops -d homeops -c \
  "UPDATE media_items SET storage_path = replace(storage_path, '/data/media/', '/storage/pool/media/')"
```

## Nightly database backup

```bash
cd ~/homeops/infra/storage
sed "s|@INFRA_DIR@|$HOME/homeops/infra|" homeops-backup.service | sudo tee /etc/systemd/system/homeops-backup.service >/dev/null
sudo cp homeops-backup.timer /etc/systemd/system/
sudo systemctl daemon-reload && sudo systemctl enable --now homeops-backup.timer
sudo systemctl start homeops-backup && ls /mnt/homeops/pool/db-backups   # try it once
```

Dumps go only to the pool and follow `BACKUP_RETENTION_DAYS`. Try a restore once
(see [backup-restore.md](backup-restore.md), using the dump from this folder).

## Test a missing drive

Do this before relying on the pool:

1. Unplug one drive. The Storage tab shows **Degraded**; uploading a photo works.
2. Reboot with it still unplugged. The server must come up and the tab must load.
3. Plug it back in, then `sudo mount /mnt/homeops/diskN`. The tab shows **Healthy**.

## Adding a drive

Format it ext4, mount it at `/mnt/homeops/disk3` with the same fstab options,
create `homeops/.pool` and `homeops/.disk-disk3`, give `homeops/` to the API's
user, add the branch to the mergerfs line in `/etc/fstab`, set
`STORAGE_DISKS=disk1,disk2,disk3`, then remount the pool and restart the stack.

## Going back

Copy `pool/media` and `pool/receipts` back into the Docker volumes (reverse the
commands above), reverse the path update, remove `COMPOSE_FILE` from
`infra/.env` and run `docker compose up -d`.
