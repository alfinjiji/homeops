# Terminal: tabs, splits and saved logins — Implementation Plan
Status: Implemented in 0.7.0 (scope agreed in interview), issue #74 · Date: 2026-12-22 · Type: Feature + UI fix

## 1. Summary
The Server → Tasks → Terminal screen (added in 0.6.0) opens one shell on one empty page. On Linux its font renders with wide letter spacing, the font size cannot change, and the SSH username must be typed on every visit. This makes the terminal work like Terminator: several tabs, split panes, copy/paste, search, zoom and one-click reconnect. It also remembers the username, and optionally the password, on the device.

## 2. Requirements
### Functional
- FR-1 Bundled monospace font (JetBrains Mono, OFL) so spacing is right on every platform. A terminal colour theme that matches the app, light and dark.
- FR-2 Tabs: new, close, switch, rename-free (titled by SSH user and number). Shortcuts: Ctrl+Shift+T new tab, Ctrl+Shift+W close pane/tab, Ctrl+PageUp/PageDown switch.
- FR-3 Split panes per tab, horizontal and vertical, draggable divider, focus follows tap. Shortcuts: Ctrl+Shift+E (side by side), Ctrl+Shift+O (stacked), Alt+arrows move focus.
- FR-4 Copy (Ctrl+Shift+C, or select-to-copy menu), paste (Ctrl+Shift+V, Ctrl+V), right-click / long-press menu, select all.
- FR-5 Find in scrollback (Ctrl+Shift+F) with next/previous and hit highlighting.
- FR-6 Font zoom: Ctrl +, Ctrl −, Ctrl 0, and buttons; the size is remembered.
- FR-7 Reconnect an ended pane in place; "reopen last tabs" restores the layout (not the content) after the screen is closed.
- FR-8 Saved login: the username and a label are remembered per HomeOps server. A "Remember password on this device" toggle stores the password in the OS secure storage (native only). Without the toggle the password is held in memory only while the screen is open, so new tabs and panes do not ask again. "Forget saved login" is always visible when something is saved.
- FR-9 Phone layout: tab strip that scrolls, split is stacked, extra-keys bar acts on the focused pane, long-press for the menu.

### Non-functional
- NFR-1 No secret at rest except the optional password in the platform keyring; never in preferences, logs, URLs or the audit trail.
- NFR-2 A wrong or stale saved password is deleted on the first failure and does not fan out to other panes.
- NFR-3 Server stays light on a 2 GB host: session caps are enforced per user and in total.
- NFR-4 Works from 320 px wide.

### Out of scope
SSH keys, several different servers, session persistence across app restarts (the shell itself), saving scrollback.

## 3. Decisions
| Decision | Choice | Why |
|---|---|---|
| Where a password may be saved | `flutter_secure_storage` on Android, iOS, Linux, macOS, Windows; never on web | The web token store is plain localStorage |
| Key for saved login | per API base URL | A different HomeOps server must not receive this password |
| Saved password and unencrypted address | never sent automatically; the user must tap Connect | The password would cross the network in clear text |
| Keyring unavailable (locked, missing) | treated as nothing saved, no crash | Linux keyrings are often absent |
| Sign out of HomeOps | deletes saved terminal logins | A saved secret should not outlive the session |
| Layout memory | non-secret JSON in secure storage under the same key family | Avoids a new dependency (`shared_preferences`) |
| Server session limits | total cap `TERMINAL_MAX_SESSIONS` (default 8) and per-user cap 6; login limiter 5 → 15 per 5 min; ticket limiter 10 → 30 | Tabs and splits open several sockets at once; the host has 1.7 GB RAM |
| Failure reason on the wire | error frame gains `code`: `auth`, `host_key`, `unreachable`, `busy`, `rate_limited` | The client must tell a wrong password from a network fault to clear the saved one and stop pending logins |
| Client structure | one `PaneSession` (ChangeNotifier) per shell; a split tree per tab; a tab list | The old screen held one socket, decoder and Ctrl flag in the page state |

## 4. Work
1. API: `TERMINAL_MAX_SESSIONS`, per-user cap, higher limiter budgets, `code` on error frames; tests.
2. App: font + theme; `PaneSession`, split tree, tabs; shortcuts, menu, search, zoom; saved login store; reconnect and restore; phone keys bar; sign-out wipe.
3. Tests: widget tests at 390 px and desktop widths with a socket per pane; store tests; API tests.
4. Docs: runbook note, `.env.example`; version 0.7.0.

## 5. Risks
- xterm 4.0.0 is pinned; search uses `buffer.lines` scanning plus `TerminalController.highlight`. Mitigation: keep it in one small class.
- Many panes open at once may hit the busy cap. Mitigation: disable New/Split at the cap and show the server's message.
- A locked Linux keyring prompts for an unlock. Mitigation: only touch it when the user opens the screen or toggles Remember.
