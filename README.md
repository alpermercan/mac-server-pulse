# Server Pulse

Live CPU, memory, swap, disk and Docker usage of your Linux servers, in the macOS menu bar and as a
desktop widget.

No agent to install on the servers and no account anywhere: Server Pulse uses the `ssh` you already
have. If `ssh myserver` works in Terminal, it works here.

<p align="center">
  <img src="docs/menu.png" alt="The Server Pulse menu with three servers showing CPU, RAM, swap and disk bars" width="360">
  &nbsp;
  <img src="docs/widget-medium.png" alt="Medium desktop widget with CPU, RAM and disk for three servers" width="364">
</p>

## Features

- **Compact menu bar icon** that turns into a flame when a server runs hot and a warning sign when
  one is unreachable; click it for the details
- **Settings window** to add, rename, reorder and test servers, pick an SSH key, and import hosts
  from `~/.ssh/config`. No JSON editing needed
- **Per-server cards**: CPU (with load and core count), RAM, swap and disk, with uptime
- **Docker aware**: container count and the busiest containers by memory. Coolify resource names
  and Docker Compose service names are shown instead of generated container names
- **Desktop widget** in small, medium and large sizes (macOS 14+)
- **One SSH session per server**: the remote shell streams a sample every few seconds, so there is a
  single login instead of one per refresh. Sessions reconnect on their own after network drops and
  as soon as the Mac wakes from sleep; meanwhile the last readings stay visible, dimmed
- **Reads only `/proc`, `df` and `docker`**. Nothing is written on the server

## Requirements

- macOS 14 Sonoma or later
- Linux servers you can reach with key-based SSH (`ssh user@host` with no password prompt)
- Docker figures need a user that can run `docker` (root, or a member of the `docker` group)

## Install

```sh
curl -fsSL https://raw.githubusercontent.com/alpermercan/mac-server-pulse/main/install.sh | bash
```

Downloads the latest release, checks its code signature, installs it to `/Applications` and
launches it. Or grab `ServerPulse.zip` from
[Releases](https://github.com/alpermercan/mac-server-pulse/releases), unzip it and drag the app to
`/Applications`. Releases are signed but not notarized, so a manually downloaded copy needs
**System Settings ▸ Privacy & Security ▸ Open Anyway** once; the script above skips that.

### Updates

Server Pulse checks GitHub for a newer release when it starts and every six hours. When there is
one, an **Update to x.y.z** button appears at the top of the menu: click it and the app downloads
the release, verifies that it is signed by the same developer as the copy you are running, replaces
itself and relaunches. Your servers and settings are kept. Turn the automatic check off, or check
by hand, from the **⋯** menu in Settings. The check is a single request to the GitHub API and sends
nothing but the app version.

If you built the app yourself, its signature will not match the releases, so the button opens the
release page instead of installing.

## Build from source

```sh
brew install xcodegen
git clone https://github.com/alpermercan/mac-server-pulse.git
cd mac-server-pulse
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then fill in your team, see below
make install
```

`make install` builds the app, copies it to `/Applications` and launches it. Other targets:
`make` (build only), `make run`, `make uninstall`, `make clean`, and `make release VERSION=x.y.z`
to publish a GitHub release (bump `MARKETING_VERSION` in `project.yml` first).

### Signing and the widget

The menu bar app works with an ad-hoc signature, so `Config/Local.xcconfig` is optional for it.

The **desktop widget needs a real signing identity**. macOS only loads widget extensions signed by
a team, and the app shares readings with the widget through an App Group that carries the team ID.
Put your team ID and your "Apple Development" identity in `Config/Local.xcconfig`. A paid
membership is not needed for a local build; the personal team you get by signing in to Xcode with
an Apple ID should be enough.

## Quick start

1. Launch Server Pulse. With no servers configured, the settings window opens by itself.
   Later, open it from the menu bar icon: **Settings…** (⌘,).
2. Click **+**, then fill in a **Name** (anything you like) and the **Host**. Add a **User**,
   **Port** or **SSH key** only if `ssh` needs them. Already have hosts in `~/.ssh/config`? Use
   **⋯ ▸ Import Hosts from ~/.ssh/config**.
3. Click **Test Connection**. You should see something like
   `Connected · Linux 6.8.0 · 4 cores · Docker available`.
4. Click **Save**. The server appears in the menu straight away.

<p align="center">
  <img src="docs/settings.png" alt="Settings window with a server list on the left and the connection form on the right" width="620">
</p>

To rename a server, change its name and save: the live connection is kept. Drag servers in the
list to reorder them. Right-click a card in the menu to jump to its settings.

Server Pulse never asks for passwords. If **Test Connection** reports that the host key is unknown,
it offers **Trust Host Key and Retry**. Use it only for a server you control.

## Configuration file

Everything in the settings window is stored in `~/.config/server-pulse/servers.json`, which you
can also edit by hand or keep in your dotfiles. The app picks up changes as soon as the file is
saved. On first launch the file is pre-filled with the hosts in `~/.ssh/config`.

```json
{
  "refreshSeconds": 10,
  "servers": [
    { "name": "Web", "host": "203.0.113.10", "user": "root" },
    { "name": "Staging", "host": "staging", "docker": false },
    { "name": "Backup", "host": "backup.example.com", "user": "ops", "port": 2222,
      "identityFile": "~/.ssh/backup_ed25519" }
  ]
}
```

| Key | Required | Meaning |
| --- | --- | --- |
| `name` | yes | Label shown in the menu and the widget |
| `host` | yes | IP, hostname, or a `Host` alias from `~/.ssh/config` |
| `user` | no | SSH user. Defaults to whatever `ssh` would use |
| `port` | no | SSH port |
| `identityFile` | no | Private key to use for this server |
| `docker` | no | Set to `false` to skip container figures. Default `true` |
| `refreshSeconds` | no | Seconds between samples, 2–300. Default 10 |

Set `SERVER_PULSE_CONFIG_DIR` to use a different folder. Launching with `--demo` shows simulated
servers without connecting anywhere, which is how the screenshots here were made.

## Adding the widget

Right-click the desktop, choose **Edit Widgets…**, search for **Server Pulse** and drag a size onto
the desktop or into Notification Center.

<p align="center">
  <img src="docs/widget-small.png" alt="Small widget showing two servers" width="170">
</p>

The widget draws what the app last sampled. macOS gives a background app a small daily budget of
widget redraws and ignores further requests once it is spent, so the app asks for one every 15
minutes, and within 5 minutes when a server goes down, comes back or crosses a threshold. Click the
↻ time stamp at the bottom of the widget to redraw it with the latest readings at any moment: that
is not counted against the budget. A server that is reconnecting keeps its last figures, dimmed,
with "connecting…" or "offline" next to its name. The whole widget dims when the readings are more
than 20 minutes old, for example when the app is not running. Tick **Open at Login** so it keeps running.

## How it works

For each server the app starts `ssh … sh -s` and sends a small POSIX shell loop over stdin. Every
interval the loop prints `key=value` lines read from `/proc/stat`, `/proc/meminfo`,
`/proc/loadavg`, `/proc/uptime` and `df -kP /`, plus `docker ps` and `docker stats` every 30
seconds. CPU usage is computed on the Mac from the difference between two `/proc/stat` samples.
When the app quits, the SSH session closes and the loop ends with it.

The latest readings are written to the App Group container so the widget can draw them. Nothing is
sent anywhere other than your own servers.

## License

[MIT](LICENSE)
