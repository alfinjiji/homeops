# Terminal spike (3.1): go

Checked with Flutter 3.50.2 and Dart 3.14.2.

| Check | Result |
|---|---|
| `dartssh2` 4.5.0 and `shelf_web_socket` 3.0.0 compile with `dart compile exe` | Pass. Needs the API SDK constraint `^3.5.0`. |
| `xterm` 4.0.0 in an app that uses `material_ui` | Pass: `flutter analyze` and `flutter build web` succeed. It still imports the deprecated `flutter/material.dart`, so a future Flutter may remove that; the replacement would be a fork of `xterm`. |
| WebSocket path: app tunnel, Tailscale serve, Caddy, content security policy | Read from the code, not run: the tunnel is a Go `httputil.ReverseProxy`, which passes upgrades and requires `X-HomeOps-Net-Token`; Caddy's `connect-src 'self'` covers `ws:`/`wss:` to the same host. |

Left to check by hand: the terminal in Safari (iPhone web app) and through the
tunnel on a phone away from home.
