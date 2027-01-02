#!/bin/bash
# aouateos-recovery: each action calls the right tool, and remembered mounts are switched off safely.
set -u
cd "$(dirname "$0")/.." || exit 1
R=packaging/aouateos-base/usr/sbin/aouateos-recovery
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/bin" "$T/fw"; : > "$T/log"
for t in aouateos-net aouateos-firewall aouateos-2fa aouateos-snapshot aouateos-firstboot aouateos-support; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/log"\n' "$t" "$T" > "$T/bin/$t"; chmod +x "$T/bin/$t"
done
export AOUATEOS_RECOVERY_BIN="$T/bin" AOUATEOS_FSTAB="$T/fstab" AOUATEOS_FWDIR="$T/fw"
run() { bash "$R" "$@" 2>&1; }
run network >/dev/null; grep -qx 'aouateos-net set dhcp' "$T/log" && ok "network: set back to DHCP" || no "network: $(cat "$T/log")"
run firewall >/dev/null; grep -qx 'aouateos-firewall disable web-public' "$T/log" && grep -qx 'aouateos-firewall apply' "$T/log" && ok "firewall: web-public off, rules reloaded" || no "firewall"
run 2fa chris >/dev/null; grep -qx 'aouateos-2fa reset chris' "$T/log" && ok "2fa reset for the named user" || no "2fa"
run 2fa | grep -q usage && ok "2fa needs a user" || no "2fa without user"
run snapshots >/dev/null; grep -qx 'aouateos-snapshot list' "$T/log" && ok "snapshots listed" || no "snapshots"
run rollback 5 >/dev/null; grep -qx 'aouateos-snapshot rollback 5' "$T/log" && ok "rollback passes the id" || no "rollback"
run rollback | grep -q usage && ok "rollback needs an id" || no "rollback without id"
run firstboot >/dev/null; run support >/dev/null; grep -qx 'aouateos-firstboot ' "$T/log" || grep -q '^aouateos-firstboot' "$T/log"; grep -q '^aouateos-support' "$T/log" && ok "firstboot and support run" || no "firstboot/support"
printf 'UUID=aaa / btrfs defaults 0 0\nUUID=bbb /mnt/media ext4 rw,nofail 0 0 # aouateos-disk\n# UUID=ccc /mnt/old ext4 rw 0 0 # aouateos-disk\n' > "$T/fstab"
run mounts | grep -q 'Turned off 1 ' && ok "mounts: counts only active remembered mounts" || no "mounts output"
grep -q '^#recovery: UUID=bbb' "$T/fstab" && grep -q '^UUID=aaa / btrfs' "$T/fstab" && ok "only the tagged mount line is commented out" || no "fstab: $(cat "$T/fstab")"
[ "$(grep -c '^#recovery:' "$T/fstab")" = 1 ] && ok "an already-commented line is left alone" || no "double comment"
[ -f "$T/fstab.recovery-bak" ] && ok "a copy of fstab is kept" || no "no fstab backup"
run mounts | grep -q 'No remembered' && ok "running it twice is harmless" || no "second run"
run bogus >/dev/null; [ $? = 2 ] && ok "unknown command refused" || no "bogus accepted"
[ "$fail" = 0 ] && echo "recovery checks ok"
exit "$fail"
