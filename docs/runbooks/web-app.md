# Web app and server status

## Web app (iPhone and browsers)

The server serves the app at `/app/`. It is the same app as on Android and
desktop, minus what a browser cannot do: folder backup, the built-in tunnel
and QR pairing, barcode scanning, video playback (save the video instead),
scheduled device notifications and in-app updates.

Install or update it on the server (after `git pull`):

```bash
cd infra
./web/fetch-web.sh            # downloads the latest release into web/dist
docker compose up -d          # only needed once, to mount web/ and the Caddyfile
```

Open `http://<server>:<HTTP_PORT>/app/`. **Settings → Web app** shows the link.

**iPhone:** use the Tailscale HTTPS address
(`https://<server>.<tailnet>.ts.net/app/`, see `anywhere-access.md`), so it
also works away from home. In Safari tap *Share → Add to Home Screen*.

The page runs under a strict content security policy and only talks to the
server that served it. The one exception is fonts for scripts the bundled font
does not cover (emoji, Indic text and so on), fetched from
`fonts.gstatic.com`. Sign-in tokens are kept in the browser's storage, so log
out on shared computers.

To build it yourself instead of downloading:

```bash
cd apps/homeops
flutter build web --release --base-href /app/ --no-web-resources-cdn
rm -rf ../../infra/web/dist && cp -r build/web ../../infra/web/dist
```

## Server → Health

Needs the agent: `COMPOSE_PROFILES` includes `health` (or
`docker compose --profile health up -d`). It reports every 10 s
(`AGENT_SAMPLE_SECONDS`): processor, memory, temperature, load, network speed,
uptime, battery and every mounted drive.

### Drive health, power, backup and remote access

These need root on the host, which the containers do not have. A small script
run by a systemd timer collects them once a minute and writes
`/var/lib/homeops/status.json`, which the agent reads:

```bash
sudo apt install smartmontools
sudo ./infra/host/install.sh            # sudo ./infra/host/install.sh --remove
```

The script is copied to `/usr/local/lib/homeops`, so run the command again
after an upgrade that changes `infra/host/`.

**Power** is the processor and memory only (Intel/AMD RAPL sensor), so the
whole machine draws more. On battery it shows the whole machine. For the real
figure at the wall, add a Shelly or Tasmota plug under
**Usage → Server power → Customize**. House electricity is separate: see
**Utilities**, fed from your electricity bills.

## Starting and stopping services

Buttons appear only for services named in `DOCKER_ALLOW_LIST` in `infra/.env`
(for example `DOCKER_ALLOW_LIST=jellyfin,nextcloud`), then
`docker compose up -d`. The Docker proxy allows listing, stats, start, stop
and restart, and nothing else (`infra/docker-proxy/haproxy.cfg.template`).
