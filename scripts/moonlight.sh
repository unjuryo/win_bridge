#!/bin/bash
set -euo pipefail
target="$HOME/Applications/Moonlight.app"
[[ ! -e "$target" && ! -e /Applications/Moonlight.app ]] || { echo '已存在 Moonlight，不覆盖'; exit 0; }
tmp=$(mktemp -d)
dmg=${1:-$tmp/Moonlight.dmg}
if [[ -z ${1:-} ]]; then
  curl -fL https://github.com/moonlight-stream/moonlight-qt/releases/download/v6.2.0/Moonlight-6.2.0.dmg -o "$dmg"
fi
echo "43617e5210d53968fcfb4a46526d1625a9056c6fe97e731673c31193dae776fc  $dmg" | shasum -a 256 -c -
hdiutil attach -readonly -nobrowse -mountpoint "$tmp/disk" "$dmg"
trap 'hdiutil detach "$tmp/disk"' EXIT
codesign --verify --strict --deep "$tmp/disk/Moonlight.app"
mkdir -p "$HOME/Applications"
ditto --norsrc "$tmp/disk/Moonlight.app" "$target"
codesign --verify --deep --strict "$target"
