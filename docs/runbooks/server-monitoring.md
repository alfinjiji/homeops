# Server monitoring (System and Tasks)

**Server → System** shows the machine's specs and what fills the system drive.
**Server → Tasks** (admins only) shows processes, system services, timers and
cron jobs. Both only read: nothing on the server is changed.

## Install or upgrade

```bash
git pull
cd infra
docker compose up -d --build          # add --profile health for processes
sudo ./host/install.sh                # sudo ./host/install.sh --remove
./web/fetch-web.sh                    # if you use the web app
```

`install.sh` copies the scripts to `/usr/local/lib/homeops`, so run it again
after an upgrade that changes `infra/host/`. The app says so when the files are
out of date. It creates the group `homeops-read` (GID 7420) that the API
container joins to read the reports. If that GID is taken, run
`sudo HOMEOPS_GID=<n> ./host/install.sh` and put `HOMEOPS_GID=<n>` in
`infra/.env`.

## What is collected

| File in `/var/lib/homeops` | Written | Holds |
|---|---|---|
| `system.json` | every minute | specs, services, timers, cron jobs (program names only), the last log lines of failed units |
| `scan.json` | every 30 minutes | drive use by category, what a cleanup would free, advice |

Processes come from the health agent (`--profile health`): name, user, CPU and
memory, never command lines. They are kept in memory only.

The drive scan runs at low priority. It can take a few minutes the first time.

## One-time space changes

The app only explains these. Run them by hand, **after a backup**
([backup-restore.md](backup-restore.md)).

### Use the whole drive

Check the free space first with `sudo vgs`. This is hard to undo: an ext4
volume cannot be shrunk while in use.

```bash
sudo lvextend -l +100%FREE -r "$(findmnt -no SOURCE /)"
```

### Shrink an oversized swap file

Check the file's name with `swapon --show` (below it is `/swap.img`). A
temporary swap file keeps memory safe while the old one is replaced.

```bash
sudo fallocate -l 4G /swap.new && sudo chmod 600 /swap.new && sudo mkswap /swap.new && sudo swapon /swap.new
sudo swapoff /swap.img
sudo rm /swap.img && sudo fallocate -l 4G /swap.img && sudo chmod 600 /swap.img
sudo mkswap /swap.img && sudo swapon /swap.img
sudo swapoff /swap.new && sudo rm /swap.new
```

### Cap the system journal

So it does not grow back after a cleanup:

```bash
sudo mkdir -p /etc/systemd/journald.conf.d
printf '[Journal]\nSystemMaxUse=200M\n' | sudo tee /etc/systemd/journald.conf.d/homeops.conf
sudo systemctl restart systemd-journald
```
