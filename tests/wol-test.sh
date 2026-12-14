#!/usr/bin/env bash
# aouateos-wol with a stub ethtool and a temporary machine list.
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-wol
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/net/eth9"
echo aa:bb:cc:dd:ee:ff > "$T/net/eth9/address"
cat > "$T/bin/ethtool" <<E
#!/bin/sh
if [ "\$1" = "-s" ]; then echo "\$*" >> "$T/set"; exit 0; fi
printf 'Settings for %s:\n\tSupports Wake-on: pumbg\n\tWake-on: d\n' "\$1"
E
chmod +x "$T/bin/ethtool"
# status reads /sys/class/net; point the script at a fake one by wrapping `cat` paths via the iface override
export AOUATEOS_WOL_IFACE=eth9 AOUATEOS_WOL_LIST=$T/list AOUATEOS_WOL_LINK=$T/link/50.link PATH=$T/bin:$PATH
sed "s#/sys/class/net/#$T/net/#g" "$S" > "$T/wol"; chmod +x "$T/wol"
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
out=$("$T/wol" status)
chk "status shows mac" '[[ $out == *"mac=aa:bb:cc:dd:ee:ff"* ]]'
chk "status says supported, not enabled" '[[ $out == *"supported=yes"* && $out == *"enabled=no"* ]]'
if [ "$(id -u)" = 0 ]; then
    "$T/wol" enable >/dev/null
    chk "enable sets wol g" 'grep -q -- "-s eth9 wol g" "$T/set"'
    chk "enable writes .link" 'grep -q "WakeOnLan=magic" "$T/link/50.link" && grep -q "PermanentMACAddress=aa:bb:cc:dd:ee:ff" "$T/link/50.link"'
    "$T/wol" add Desktop 11:22:33:44:55:66; "$T/wol" add NAS AA:BB:CC:00:11:22
    "$T/wol" add Desktop 11:22:33:44:55:77
    out=$("$T/wol" status)
    chk "machines listed" '[[ $out == *"machine=Desktop|11:22:33:44:55:77"* && $out == *"machine=NAS|aa:bb:cc:00:11:22"* ]]'
    chk "re-adding replaces, not duplicates" '[ "$(grep -c "^Desktop|" "$T/list")" = 1 ]'
    chk "bad mac rejected" '! "$T/wol" add X 11:22:33 2>/dev/null'
    chk "bad name rejected" '! "$T/wol" add "-x" 11:22:33:44:55:66 2>/dev/null'
    "$T/wol" remove Desktop
    chk "remove works" '! grep -q "^Desktop|" "$T/list" && grep -q "^NAS|" "$T/list"'
    chk "disable removes link" '"$T/wol" disable >/dev/null && [ ! -e "$T/link/50.link" ]'
fi
chk "unknown machine refused" '! "$T/wol" wake nosuchmachine 2>/dev/null'
if command -v python3 >/dev/null; then
    # sending to a MAC works (broadcast may be unavailable in a sandbox: accept a clean error)
    "$T/wol" wake aa:bb:cc:dd:ee:ff >/dev/null 2>&1 || echo "note: broadcast not possible here"
fi
[ $fail = 0 ] && echo "wake-on-lan: ok"
exit $fail
