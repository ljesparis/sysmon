#!/bin/bash
# Builds the plugin and installs it in ~/.config/omarchy/plugins/<id>/, where <id>
# is the one in manifest.json. Safe to run again after each change.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

for cmd in zig jq omarchy; do
  command -v "$cmd" >/dev/null || { echo "Missing '$cmd'" >&2; exit 1; }
done

id=$(jq -er .id manifest.json)
if ! grep -qF "moduleName: \"$id\"" ui/BarWidget.qml; then
  echo "moduleName in ui/BarWidget.qml does not match the id '$id' in manifest.json" >&2
  exit 1
fi

# Validate before touching whatever is already installed.
zig build --release=safe
omarchy plugin validate zig-out

dest="$HOME/.config/omarchy/plugins/$id"
zig build --release=safe --prefix "$dest"

# If it is already on the bar, this leaves it where it is.
omarchy-shell shell reloadPlugins
omarchy bar put "$id" --section centerEnd --index 0
echo "Installed in $dest"
