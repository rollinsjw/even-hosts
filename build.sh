#!/bin/zsh
# Builds Even Hosts and installs it to ~/Applications/Even Hosts.app.
set -euo pipefail
cd "${0:A:h}"

swift build -c release

app="$HOME/Applications/Even Hosts.app"
pkill -x EvenHosts 2>/dev/null || true
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp .build/release/EvenHosts "$app/Contents/MacOS/EvenHosts"
cp Info.plist "$app/Contents/Info.plist"
codesign --force --sign - "$app" >/dev/null 2>&1

echo "Installed $app"
if [[ "${1:-}" == "--open" ]]; then
  open "$app"
fi
