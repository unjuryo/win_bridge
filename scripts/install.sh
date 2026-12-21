#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
scripts/build.sh
scripts/moonlight.sh
apps="$HOME/Applications"
mkdir -p "$apps"
stage=$(mktemp -d "$apps/.wingames.XXXXXX")
ditto -xk dist/wingames.zip "$stage"
codesign --verify --strict "$stage/wingames.app"
target="$apps/wingames.app"
stamp=$(date +%s)
ours() {
  [[ -d "$1" && ! -L "$1" && $(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$1/Contents/Info.plist" 2>/dev/null) == local.winbridge.Windows ]]
}
if [[ -e "$target" ]]; then
  ours "$target" || { echo '目标是另一个应用，已保留。' >&2; exit 1; }
  mv "$target" "$target.backup.$stamp"
fi
if ! mv "$stage/wingames.app" "$target"; then
  if [[ -d "$target.backup.$stamp" ]]; then mv "$target.backup.$stamp" "$target"; fi
  exit 1
fi
rmdir "$stage"
codesign --verify --strict "$target"
legacy="$apps/Windows.app"
if ours "$legacy"; then mv "$legacy" "$legacy.backup.$stamp"; fi
echo "$target"
