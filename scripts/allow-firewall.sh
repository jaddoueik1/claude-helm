#!/bin/bash
# Allows Helm to receive incoming network connections through the macOS
# Application Firewall (needed for phone/LAN/Tailscale access). Run with sudo:
#   sudo bash scripts/allow-firewall.sh
set -e

FW=/usr/libexec/ApplicationFirewall/socketfilterfw
APP="/Applications/Helm.app"
BIN="/Applications/Helm.app/Contents/MacOS/Helm"

if [ "$(id -u)" != "0" ]; then
  echo "Run with sudo:  sudo bash scripts/allow-firewall.sh"
  exit 1
fi

"$FW" --add "$BIN" || true
"$FW" --unblockapp "$BIN" || true
"$FW" --add "$APP" || true
"$FW" --unblockapp "$APP" || true
# Reload so the change takes effect immediately.
pkill -HUP socketfilterfw 2>/dev/null || true
echo "Helm is now allowed through the firewall. Reconnect from your phone."
