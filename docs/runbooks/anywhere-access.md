# Anywhere access, media backup and host health

This covers the three features added in `docs/plans/anywhere-media-health.md`.
Everything is optional and off until you set it up; a plain
`docker compose up -d` behaves as before.

## 1. Reaching the server away from home (private tunnel)

The server joins your tailnet through a Tailscale sidecar; each paired app joins
the same tailnet by itself with an embedded node (`native/homeops-net`), so the
phone/PC does not need the Tailscale app. Only the HomeOps port is reachable.

1. In the Tailscale admin console apply `infra/tailscale/acl.example.json`
   (tags `tag:homeops-server` / `tag:homeops-client`; clients may reach the
   server on port 443 only).
   Under **DNS**, also enable **MagicDNS** and **HTTPS Certificates**: the apps
   connect over HTTPS, and the sidecar needs a certificate for the server name.
2. Create an **auth key** for the server (tag `tag:homeops-server`) and an
   **OAuth client** with the `auth_keys` write scope (used to mint single-use
   keys for new devices).
3. In `infra/.env` set `TS_AUTHKEY`, `TS_HOSTNAME`, `TS_OAUTH_CLIENT_ID`,
   `TS_OAUTH_CLIENT_SECRET`, `TS_TAILNET`, `SERVER_TAILNET_HOST` (the MagicDNS
   name) and `SERVER_LAN_URL` (the address used at home).
4. `cd infra && docker compose --profile anywhere up -d`.
5. In the app: **Settings → Devices → Add device** and scan the QR with the new
   device (**Login → Pair with QR code**). The QR holds a single-use key and a
   10-minute pairing code; neither is stored on the device afterwards.

Check the connection any time under **Server → Network** in the app: it shows
whether the server is online on the tailnet, its Tailscale IP and name, when its
key expires, and which paired devices are online (admins). See
`server-monitoring.md`.

The app tries the home address first (≈1 s) and only starts the tunnel when it
does not answer, so nothing changes while you are home.

### Platform status
| Platform | Away-from-home tunnel |
|---|---|
| Linux / Windows / macOS | Works when `homeops-net` sits next to the app executable (build: `cd native/homeops-net && go build`). Packaging it into the release bundles is a follow-up. |
| Android | The same tunnel code is built into the APK as `homeopsnet.aar` (`gomobile bind`, arm64 only) and reached over a platform channel. A foreground-service notification is shown only while a backup runs. **Needs an on-device test** (tailnet join, upload over mobile data, battery). On non-arm64 devices or a build without the library, the app falls back to the home network or any VPN you already run, e.g. the Tailscale app. |
| iOS | CI builds an **unsigned** `.ipa` (`flutter build ios --no-codesign`); it works on the home network while the app is open. No away-from-home tunnel and no background sync on iOS yet; installing on a device needs your own Apple signing. |

Not implemented yet: certificate pinning from `SERVER_CERT_FINGERPRINT`
(the value is carried in the QR but not enforced), revoking a device from the
tailnet automatically (revoking in the app signs it out; remove the node in the
Tailscale console too).

## 2. Media backup and the gallery

* Photos and videos are stored under `MEDIA_HOST_DIR` (default: the `media`
  Docker volume) at `/data/media`. Back this directory up like the database.
* Uploads are resumable and verified with SHA-256; the same file is never stored
  twice for one account.
* The library is shared with the household. Each account can mark items (or all
  new uploads) **private**: only the owner can list, view or download them, and
  admins get no exception.
* **Sync** screen: pick folders, automatic on the home network, optional sync
  over the internet (mobile data and charging rules, daily cap). Folder access
  uses a directory picker (desktop; Android needs a path the app may read).
  "Free up space after backup" is **off by default**; the manual
  **Clear backed-up media** re-checks every file against the server and its
  hash before deleting.
* Not implemented yet: background sync while the app is closed (Android
  WorkManager), MediaStore/scoped-storage deletion prompts, video thumbnails.

## 3. Host health and usage

* Health agent: `docker compose --profile health up -d` starts `homeops-agent`,
  which reads `/proc` and `/sys` (CPU, memory, load, temperature, battery
  charge and health, disks) and posts to the API with `AGENT_TOKEN`
  (`openssl rand -hex 32`). Raw samples are kept briefly and rolled up hourly.
* Usage: **Server → Usage**. Defaults are Electricity (kWh), Internet (GB),
  Storage (GB) and Bills. Electricity is real kWh from a **Shelly** or
  **Tasmota** smart plug: add the plug's address under *Customize / Add
  metric*. Admins can set the billing-cycle day, 6/12-month history, an alert
  limit, and add manual metrics (water, gas…) with readings.

## Troubleshooting
* *Away from home, the app opens but data will not load* — the app tries, in
  order: your saved home address, the server's private-network name
  (`https://SERVER_TAILNET_HOST`, works whenever the device is on the tailnet,
  e.g. the Tailscale app is on), then the embedded node (paired devices).
  Check: (1) `SERVER_TAILNET_HOST` is set in `infra/.env` to the real MagicDNS
  name and the API was restarted, so signed-in apps can learn it (or type it
  under **Settings → Server connection → Away-from-home address**);
  (2) the `tailscale` container is running (`--profile anywhere`) and HTTPS
  certificates are enabled for your tailnet; (3) your ACL lets your devices
  reach `tag:homeops-server:443` (see `infra/tailscale/acl.example.json`,
  including the `autogroup:member` line for the Tailscale app).
* *Health shows "No health data"* — the agent is not running or `AGENT_TOKEN`
  differs between the `api` and `agent` services.
* *Pairing says the server is not reachable* — join home Wi-Fi, or check the
  tailnet ACL and that `homeops-net` is bundled next to the app (desktop).
* *Electricity empty* — open the plug URL in a browser from the server host;
  the API polls it every minute.
