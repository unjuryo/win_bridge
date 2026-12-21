#!/bin/bash
set -euo pipefail
dev=en0
target=192.168.250.2
ip=192.168.250.1
state="$HOME/Library/Application Support/WinBridge"
flag="$state/en0-alias"
manual="$state/en0-manual-from-dhcp"
check() {
  ifconfig "$dev" | grep -E 'inet |media:|status:'
  route -n get "$target" | grep -E 'destination:|interface:|gateway:'
  route -n get default | grep -E 'gateway:|interface:'
  scutil --proxy | grep Enable || true
}
case ${1:-check} in
  check) check ;;
  apply)
    check
    [[ ! -e "$flag" && ! -e "$manual" ]] || { echo '已有记录，先检查或回滚'; exit 1; }
    ifconfig "$dev" | grep -q 'status: active'
    networksetup -listallhardwareports | grep -A1 '^Hardware Port: Ethernet$' | grep -q 'Device: en0'
    if ifconfig "$dev" | grep 'inet ' | grep -qv 'inet 169.254\.'; then echo 'en0 已使用，停止'; exit 1; fi
    route -n get "$target" | grep -q 'destination: default' || { echo '已有具体路由，停止'; exit 1; }
    if netstat -rn -f inet | grep -Eq '^192\.168\.250([./ ]|$)'; then echo '已有重叠路由'; exit 1; fi
    mkdir -p "$state"
    networksetup -getinfo Ethernet | grep -q '^DHCP Configuration'
    networksetup -setmanual Ethernet "$ip" 255.255.255.0 ""
    touch "$manual"
    sleep 2
    if ! route -n get "$target" | grep -q 'interface: en0'; then "$0" rollback; exit 1; fi
    check ;;
  rollback)
    if [[ -e "$manual" ]]; then
      networksetup -getinfo Ethernet | grep -q '^IP address: 192.168.250.1$' || { echo '地址已变化，停止'; exit 1; }
      networksetup -setdhcp Ethernet
      unlink "$manual"
      check
      exit 0
    fi
    [[ -e "$flag" ]] || { echo '无本脚本的地址记录'; exit 1; }
    if ifconfig "$dev" | grep -q 'inet 192\.168\.250\.1 netmask 0xffffff00'; then
      sudo ifconfig "$dev" inet "$ip" -alias
    fi
    unlink "$flag"
    check ;;
  *) echo 'check | apply | rollback'; exit 2 ;;
esac
