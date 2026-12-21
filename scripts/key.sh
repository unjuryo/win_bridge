#!/bin/bash
set -euo pipefail
mkdir -p "$HOME/.ssh"
key="$HOME/.ssh/winbridge"
if [[ ! -e "$key" ]]; then
  ssh-keygen -t ed25519 -f "$key" -C winbridge
fi
/usr/bin/ssh-add --apple-use-keychain "$key"
cat "$key.pub"
