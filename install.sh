#!/bin/bash
#
# Installs the latest Server Pulse release into /Applications.
#
#   curl -fsSL https://raw.githubusercontent.com/alpermercan/mac-server-pulse/main/install.sh | bash
#
# Later versions are offered inside the app: an "Update" button appears in the menu.
set -euo pipefail

REPO="alpermercan/mac-server-pulse"
APP_NAME="ServerPulse.app"
INSTALL_DIR="/Applications"

say() { printf '\033[1m==>\033[0m %s\n' "$1"; }
fail() { printf '\033[1;31mError:\033[0m %s\n' "$1" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || fail "Server Pulse only runs on macOS."
major="$(sw_vers -productVersion | cut -d. -f1)"
[ "$major" -ge 14 ] || fail "macOS 14 Sonoma or later is required (found $(sw_vers -productVersion))."

say "Looking up the latest release of $REPO"
download_url="$(
  curl -fsSL "https://api.github.com/repos/$REPO/releases/latest" \
    | grep -o '"browser_download_url": *"[^"]*ServerPulse\.zip"' \
    | head -n 1 \
    | cut -d'"' -f4
)" || true
[ -n "$download_url" ] || fail "No published release found. Build from source instead:
       git clone https://github.com/$REPO.git && cd mac-server-pulse && make install"

workdir="$(mktemp -d)"
trap 'rm -rf "$workdir"' EXIT

say "Downloading $download_url"
curl -fsSL "$download_url" -o "$workdir/app.zip"
ditto -x -k "$workdir/app.zip" "$workdir/unpacked"
[ -d "$workdir/unpacked/$APP_NAME" ] || fail "The downloaded archive did not contain $APP_NAME."
codesign --verify --deep --strict "$workdir/unpacked/$APP_NAME" || fail "The download failed its code signature check."

if [ -d "$INSTALL_DIR/$APP_NAME" ]; then
  say "Replacing the existing installation"
  osascript -e 'quit app "ServerPulse"' >/dev/null 2>&1 || true
  sleep 1
  rm -rf "$INSTALL_DIR/$APP_NAME"
fi

say "Installing to $INSTALL_DIR"
cp -R "$workdir/unpacked/$APP_NAME" "$INSTALL_DIR/"

# Releases are signed but not notarized, so macOS would refuse the first launch of a
# downloaded copy. Clearing the quarantine flag saves a trip to Privacy & Security.
xattr -dr com.apple.quarantine "$INSTALL_DIR/$APP_NAME" 2>/dev/null || true

say "Launching"
open "$INSTALL_DIR/$APP_NAME"

cat <<'MSG'

Server Pulse is now in your menu bar (the server rack icon). The settings window
opens on first launch: add a server you can reach with ssh and click Test Connection.

MSG
