#!/bin/bash
set -euo pipefail
host=${1:-192.168.250.2}
[[ "$host" =~ ^(192\.168\.|10\.|172\.(1[6-9]|2[0-9]|3[01])\.)[0-9.]+$ ]] || exit 2
read -r -p "粘贴 Windows 本机输出的 ssh-ed25519 公钥整行：" kind key rest
[[ "$kind" == ssh-ed25519 && "$key" =~ ^[A-Za-z0-9+/]{68}$ ]] || exit 2
echo "$kind $key" | ssh-keygen -lf -
read -r -p "与 Windows 显示的 SHA256 指纹一致？输入 yes 记录：" answer
[[ "$answer" == yes ]] || exit 1
mkdir -p "$HOME/.ssh"
file="$HOME/.ssh/known_hosts"
if [[ -f "$file" ]] && ssh-keygen -F "$host" -f "$file"; then
  echo "已存在记录，请核实后再操作。"; exit 1
fi
printf '\n%s %s %s\n' "$host" "$kind" "$key" >> "$file"
