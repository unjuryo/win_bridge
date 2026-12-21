#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p dist
tmp=$(mktemp -d)
mkdir -p "$tmp/FrameHUD"
host=(windows/{Direct,Display,KvmProbe,KvmRollback,LoginAudit,Power,Setup}.ps1)
hud=(windows/FrameHUD/{capture,control,meter,modes,settings_ui,telemetry,tray}.py windows/FrameHUD/{FrameHUD.pyw,Shortcut.ps1,README.md})
cp "${hud[@]}" "$tmp/FrameHUD/"
cp "${host[@]}" KVM.md WOL.md Guide.html "$tmp/"
(cd "$tmp" && zip -q -X Windows-Setup.zip FrameHUD/* *.ps1 KVM.md WOL.md Guide.html)
cp "$tmp/Windows-Setup.zip" dist/
zip -q -X "$tmp/wingames-Source.zip" .gitignore README.md KVM.md WOL.md Guide.html Info.plist Sources/*.swift Tests/*.{ps1,swift,py} scripts/*.{sh,swift} "${host[@]}" "${hud[@]}"
cp "$tmp/wingames-Source.zip" dist/
