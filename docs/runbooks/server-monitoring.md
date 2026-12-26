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

Since 0.8.0 the same installer sets up the in-app updater; see
[server-updates.md](server-updates.md), after which updating is a button in
**Server → Updates**.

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

## Cleaning up (admins)

**Server → System → Free up space** lists what can be removed and how much it
frees. Tick what you want, press **Clean selected**, and confirm. Your files,
app data and Docker volumes are never touched.

| Cleanup | What runs | What it costs you |
|---|---|---|
| Docker leftovers | `docker builder prune -af`, `docker image prune -f` | The next rebuild is slower. Volumes and images in use stay. |
| Package cache and old kernels | `apt-get clean`, then `apt-get purge` of old `linux-*` kernels that `apt-get -s autoremove` lists | The running kernel is never removed. |
| System logs | `journalctl --rotate`, `journalctl --vacuum-size=200M`, rotated files in `/var/log` | Older log history is gone. |
| Old snap versions | `snap remove <name> --revision=<n>` for disabled revisions | You cannot roll back to them, and their saved data copy goes too. |

The app never sends a command. It asks by name; a root service on the server
(`homeops-clean`) knows the fixed list above, refuses everything else, and
removes every request it reads. The request folder is
`/var/lib/homeops/requests` (writable by the `homeops-read` group, which cannot
list or read it); answers appear in `results/`. A drive scan starts after each
cleanup, so the numbers update within a minute or two.

If **Docker leftovers** fails with `mkdir /root/.docker: read-only file system`,
the installed script is older than the fix (0.8.0): run `sudo ./infra/host/install.sh`
again and press **Retry**.

If a cleanup says "The server did not answer", run
`sudo ./infra/host/install.sh` again and check
`systemctl status homeops-clean.path homeops-clean.service` and
`journalctl -u homeops-clean`.

## Network (Tailscale)

**Server → Network** shows how the server is reached away from home: whether it
is online, its Tailscale IP and name, the home address, the Tailscale version,
when its key expires, whether HTTPS and MagicDNS are on, and any warning
Tailscale reports. Admins also see the devices paired with HomeOps (name,
Tailscale IP, online or offline, direct or relayed, last seen); other members
see only how many.

It needs the `anywhere` profile (`docker compose --profile anywhere up -d`; see
`anywhere-access.md`) and the host scripts. The host script asks the Tailscale
container for `tailscale status --json` every minute and writes
`/var/lib/homeops/tailnet.json`. Only this server and nodes tagged
`tag:homeops-client` are listed, never the rest of your tailnet, and no peer's
public address is kept (just direct or relayed). No Tailscale API key is needed.
Run `sudo ./infra/host/install.sh` again after upgrading so the script is
updated; until then the page says the scripts are out of date.

## Alerts

Reminders (in the inbox and on Telegram or email, as for any reminder) open once
per problem and close when it is gone:

| Problem | When |
|---|---|
| System drive nearly full | 80% used, again at 90%; closes 2 points below |
| A service or timer failed | A unit enters the failed state. Units already failed when monitoring starts stay quiet. |
| Backup failed or overdue | The last run failed, or was more than 36 hours ago |
| Drive health | A drive reports warning or failing (existing ones stay quiet at first) |
| Hot | Above 85 °C for 5 minutes |
| Memory | Above 92% used for 5 minutes |
| Remote access offline | The server's Tailscale node has been offline for 5 minutes (existing outages stay quiet at first). Not raised when the Tailscale container is not running. |

They need the health agent (`--profile health`) and the host scripts. Reminders
go to every member, so they name the problem but never include log lines. Marking
one done does not bring it back while the problem lasts.

## Terminal (admins)

**Server → Tasks → Terminal** opens a shell on the server from the app. The app
asks the HomeOps API, which signs in to the server's SSH service with the
username and password you type. The server never stores the password;
keystrokes and the password are never logged. Only the open and close of a
session are recorded in the audit trail (with the username, not the password).

The screen works like Terminator: tabs, split panes (side by side or stacked),
copy and paste, find, text zoom, and reconnect. Each tab or pane is its own SSH
session, so up to `TERMINAL_MAX_SESSIONS` (default 8) can be open across all
admins and up to 6 per admin. Press the keyboard icon in the menu to see the
shortcuts (Ctrl+Shift+T new tab, Ctrl+Shift+E / O split, Ctrl+Shift+W close).
Every pane has a title bar like Terminator's: a menu button, the title the
shell sets (`user@host: ~/dir`), the size in characters, and close. The focused
pane's bar is in the accent colour. A phone with a single pane leaves the bar
out to keep the room.

**Remembered login (on the device, not the server).** The app remembers your SSH
username for each HomeOps server. The password is kept only if you turn on
"Remember password on this device", and only in the app's secure storage
(Android Keystore, iOS or macOS Keychain, the Linux keyring, Windows credential
store). The web app never keeps a password. A saved password is never sent
automatically on a plain `http://` address, it is deleted when the server
refuses it, and "Forget saved login" and signing out of HomeOps both remove it.

Turn it on:

1. In `infra/.env` set `TERMINAL_SSH_HOST=host.docker.internal` (and
   `TERMINAL_SSH_PORT` if sshd is not on 22), then `docker compose up -d`.
2. sshd must accept **password** login from the Docker network. Check with
   `sudo sshd -T | grep -i passwordauthentication`. If your setup allows only
   keys, either allow passwords for this machine's Docker network in
   `sshd_config` (a `Match Address 172.16.0.0/12` block) or leave the terminal off.
3. The first connection pins the server's SSH key in the database. If the key
   changes on purpose (reinstalled server), clear the pin:
   `docker compose exec db psql -U homeops -c "DELETE FROM terminal_host_keys"`
   (adjust the user and database to your `.env`).

Turn it off: set `TERMINAL_SSH_HOST=` (empty) and run `docker compose up -d`.

Good to know:

- Use the Tailscale or https address away from home. On a plain `http://`
  address the app warns you, because the password would cross the network
  unencrypted.
- A session closes after 10 minutes without input, or after an hour. Run long
  jobs in `tmux` or `screen` so they survive a closed session.
- Five wrong logins in a short time lock the terminal for a few minutes.
- Only admins can use it, and a session ends within a minute of losing admin
  access.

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
