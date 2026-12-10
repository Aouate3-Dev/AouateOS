#!/usr/bin/env bash
# Static checks that run anywhere (CI or a dev box). Checks whose tool is
# missing are reported as SKIP rather than failing.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT"
fail=0
pass() { printf '  PASS  %s\n' "$1"; }
bad()  { printf '  FAIL  %s\n' "$1"; fail=1; }
skip() { printf '  SKIP  %s (%s)\n' "$1" "$2"; }
have() { command -v "$1" >/dev/null 2>&1; }

echo "== packages"
if out=$(packaging/build-debs.sh 2>&1); then
    pass "build-debs ($(ls build/debs/*.deb | wc -l) packages)"
else
    bad "build-debs"; echo "$out"
fi
for deb in build/debs/*.deb; do
    n=$(basename "$deb")
    dpkg-deb -f "$deb" Package Version Depends >/dev/null || { bad "$n control"; continue; }
    # Every Depends entry must parse as a package relation.
    if dpkg-deb -f "$deb" Depends | tr ',' '\n' | sed 's/^ *//;s/ *$//' | grep -v '^$' \
        | grep -qvE '^[a-z0-9][a-z0-9.+-]+( \((=|>=|<=|>>|<<) [^)]+\))?$'; then
        bad "$n Depends syntax"
    fi
    # Executables really are executable inside the .deb.
    if dpkg-deb -c "$deb" | awk '$1 ~ /^-/ && $6 ~ /\/(usr\/sbin|firstboot\.d)\/./ && $1 !~ /^-rwx/ {print; e=1} END {exit !e}' >/dev/null; then
        bad "$n has non-executable scripts"
    fi
done
pass "control fields and permissions"

echo "== shell scripts"
mapfile -t scripts < <(grep -rlE '^#!(/usr/bin/env bash|/bin/bash|/bin/sh)' packaging scripts tests iso/auto iso/config/hooks | grep -v '/build/')
for s in "${scripts[@]}"; do
    case "$(head -1 "$s")" in *sh) ;; esac
    if head -1 "$s" | grep -q bash; then bash -n "$s" || bad "bash -n $s"; else sh -n "$s" || bad "sh -n $s"; fi
done
pass "syntax (${#scripts[@]} scripts)"
if have shellcheck; then
    if shellcheck -x -S warning "${scripts[@]}"; then pass "shellcheck"; else bad "shellcheck"; fi
else
    skip shellcheck "not installed"
fi

echo "== firewall"
if have nft; then
    tmp=$(mktemp -d)
    base=packaging/brenduhos-base/usr/lib/brenduhos/firewall
    cat packaging/*/usr/lib/brenduhos/firewall/available/*.nft > "$tmp/all-presets.nft"
    sed "s|/etc/brenduhos/firewall.d/\*.nft|$tmp/all-presets.nft|" "$base/main.nft" > "$tmp/main.nft"
    sed "s|/etc/brenduhos/firewall.d/\*.nft|$tmp/none/*.nft|" "$base/main.nft" > "$tmp/empty.nft"
    if err=$(nft -c -f "$tmp/main.nft" 2>&1); then
        pass "ruleset with every preset enabled"
        nft -c -f "$tmp/empty.nft" >/dev/null 2>&1 && pass "ruleset with no presets" || bad "ruleset with no presets"
    elif echo "$err" | grep -qiE 'operation not permitted|netlink'; then
        skip "nft -c" "needs CAP_NET_ADMIN"
    else
        bad "nft -c"; echo "$err"
    fi
    rm -rf "$tmp"
else
    skip "nft -c" "nftables not installed"
fi

echo "== samba"
if have testparm; then
    tmp=$(mktemp -d)
    sed "s|/etc/samba/brenduhos-shares.conf|$tmp/shares.conf|" \
        packaging/brenduhos-nas/usr/share/brenduhos/samba/smb.conf > "$tmp/smb.conf"
    # The [media] share exactly as first boot writes it.
    sed -n "/<<'SHARE'/,/^SHARE/p" packaging/brenduhos-nas/usr/lib/brenduhos/firstboot.d/20-media-share.sh \
        | sed '1d;$d' > "$tmp/shares.conf"
    if out=$(testparm -s "$tmp/smb.conf" 2>&1 >/dev/null) && ! echo "$out" | grep -qiE 'unknown parameter|error'; then
        pass "testparm"
    else
        bad "testparm"; echo "$out"
    fi
    rm -rf "$tmp"
else
    skip testparm "samba-common-bin not installed"
fi

echo "== installer"
if have debconf-set-selections; then
    if debconf-set-selections -c iso/config/includes.installer/preseed.cfg; then pass "preseed syntax"; else bad "preseed syntax"; fi
else
    skip "preseed" "debconf not installed"
fi

echo "== systemd units"
if have systemd-analyze; then
    units=(packaging/*/usr/lib/systemd/system/*.service)
    if out=$(systemd-analyze verify --man=no "${units[@]}" 2>&1 | grep -vE 'not executable|No such file|Failed to (prepare|connect)|bus|Unit .* not found|Cannot add dependency'); then
        if [ -n "$out" ]; then bad "systemd-analyze"; echo "$out"; else pass "systemd-analyze"; fi
    else
        pass "systemd-analyze"
    fi
else
    skip systemd-analyze "not installed"
fi

echo
if [ "$fail" -eq 0 ]; then echo "ALL CHECKS PASSED"; else echo "SOME CHECKS FAILED"; fi
exit "$fail"
