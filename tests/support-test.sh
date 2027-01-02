#!/bin/bash
# aouateos-support: makes a bundle, blanks secrets, keeps only the last five, refuses bad options.
set -u
cd "$(dirname "$0")/.." || exit 1
S=packaging/aouateos-base/usr/sbin/aouateos-support
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/root/var/log" "$T/root/etc/aouateos"
printf 'PASSWORD=hunter2\napi_key: abc123\nwifi_psk = secret99\nroot:$6$abcdefgh$XYZ0123456789abcdefg\n-----BEGIN RSA PRIVATE KEY----- MIIEow\nnormal line stays\n' > "$T/root/var/log/aouateos-firstboot.log"
export AOUATEOS_SUPPORT_OUT="$T/out" AOUATEOS_SUPPORT_ROOT="$T/root"
f=$(bash "$S" --lines 10 | tail -n 1)
[ -f "$f" ] && ok "a bundle is made and its path printed" || no "no bundle: $f"
[ "$(stat -c %a "$f")" = 600 ] && ok "bundle is private (600)" || no "bundle mode $(stat -c %a "$f")"
tar -tzf "$f" | grep -q 'firstboot-log.txt' && tar -tzf "$f" | grep -q 'firewall.txt' && tar -tzf "$f" | grep -q 'disks.txt' && ok "holds the log, firewall and disk files" || no "files missing"
all=$(tar -xzOf "$f")
echo "$all" | grep -q 'normal line stays' && ok "ordinary lines are kept" || no "normal line lost"
if echo "$all" | grep -q 'hunter2\|abc123\|secret99\|XYZ0123\|MIIEow'; then no "a secret reached the bundle"; else ok "passwords, keys, hashes and private keys are blanked"; fi
for _ in 1 2 3 4 5 6 7; do sleep 1; bash "$S" >/dev/null; done
[ "$(ls "$T/out"/aouateos-support-*.tar.gz | wc -l)" = 5 ] && ok "only the last five bundles are kept" || no "kept $(ls "$T/out" | wc -l)"
bash "$S" --bogus >/dev/null 2>&1; [ $? = 2 ] && ok "unknown option refused" || no "unknown option accepted"
bash "$S" --lines abc >/dev/null 2>&1; [ $? = 2 ] && ok "--lines must be a number" || no "--lines junk accepted"
grep -q 'shadow' "$S" && ! grep -q 'cat.*shadow\|/etc/shadow"' "$S" && ok "the script never reads /etc/shadow" || no "shadow referenced"
[ "$fail" = 0 ] && echo "support checks ok"
exit "$fail"
