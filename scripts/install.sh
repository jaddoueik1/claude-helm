#!/bin/bash
# Builds Helm and installs it to /Applications so it appears in Launchpad,
# Spotlight, and the Applications folder like any installed app.
# Usage: scripts/install.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="Helm.app"
DEST="/Applications/${APP}"

# 1. Build the bundle (with icon).
"${ROOT}/scripts/bundle.sh" release

# 2. Stop any running copy.
pkill -f "MacOS/Helm" 2>/dev/null || true

# 3. Install into /Applications (replace existing).
echo "Installing to ${DEST} ..."
rm -rf "${DEST}"
cp -R "${ROOT}/${APP}" "${DEST}"

# 4. Refresh LaunchServices so the icon + app register immediately.
LSREGISTER="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
if [ -x "${LSREGISTER}" ]; then "${LSREGISTER}" -f "${DEST}" || true; fi
touch "${DEST}"

echo "Installed ${DEST}"
echo "It now appears in Applications / Launchpad / Spotlight. Launch: open -a Helm"
