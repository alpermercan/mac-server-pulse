# Server Pulse

Live CPU, memory, swap, disk and Docker usage of your Linux servers, in the macOS menu bar and as a
desktop widget.

No agent to install on the servers and no account anywhere: Server Pulse uses the `ssh` you already
have. If `ssh myserver` works in Terminal, it works here.

## Features

- **Compact menu bar icon** that turns into a flame when a server runs hot and a warning sign when
  one is unreachable; click it for the details
- **Per-server cards**: CPU (with load and core count), RAM, swap and disk, with uptime
- **Docker aware**: container count and the busiest containers by memory. Coolify resource names
  and Docker Compose service names are shown instead of generated container names
- **Desktop widget** in small, medium and large sizes (macOS 14+)
- **One SSH session per server**: the remote shell streams a sample every few seconds, so there is a
  single login instead of one per refresh. Sessions reconnect on their own after network drops
- **Reads only `/proc`, `df` and `docker`**. Nothing is written on the server

## Requirements

- macOS 14 Sonoma or later
- Linux servers you can reach with key-based SSH (`ssh user@host` with no password prompt)
- Docker figures need a user that can run `docker` (root, or a member of the `docker` group)

## Build and install

```sh
brew install xcodegen
git clone https://github.com/alpermercan/mac-server-pulse.git
cd mac-server-pulse
cp Config/Local.xcconfig.example Config/Local.xcconfig   # then fill in your team, see below
make install
```

`make install` builds the app, copies it to `/Applications` and launches it. Other targets:
`make` (build only), `make run`, `make uninstall`, `make clean`.

### Signing and the widget

The menu bar app works with an ad-hoc signature, so `Config/Local.xcconfig` is optional for it.

The **desktop widget needs a real signing identity**. macOS only loads widget extensions signed by
a team, and the app shares readings with the widget through an App Group that carries the team ID.
Put your team ID and your "Apple Development" identity in `Config/Local.xcconfig`. A paid
membership is not needed for a local build; the personal team you get by signing in to Xcode with
an Apple ID should be enough.

## Configure

On first launch Server Pulse creates `~/.config/server-pulse/servers.json`, pre-filled with the
hosts in your `~/.ssh/config`. Click **Edit Servers…** in the menu to change it; the app reloads
the file as soon as you save.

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

Servers are contacted with `BatchMode=yes`, so Server Pulse never asks for a password and never
accepts an unknown host key on your behalf. If a card says the host key is not trusted, run
`ssh <host>` once in Terminal and accept it there.

## Adding the widget

Right-click the desktop, choose **Edit Widgets…**, search for **Server Pulse** and drag a size onto
the desktop or into Notification Center. The widget shows what the app last sampled; it dims when
the readings are more than five minutes old (for example when the app is not running).
Tick **Open at Login** in the menu so it keeps running.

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
