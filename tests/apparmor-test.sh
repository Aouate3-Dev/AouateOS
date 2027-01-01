#!/bin/bash
# aouateos-apparmor against a fake /etc (no kernel or apparmor_parser needed).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TOOL=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-apparmor
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fail=1; }
export AOUATEOS_AA_ETC=$T/etc AOUATEOS_AA_NOLOAD=1 AOUATEOS_AA_ROOT=$T/root AOUATEOS_AA_SHARE=$ROOT/packaging/aouateos-nas/usr/share/aouateos/apparmor
export AOUATEOS_AA_KERNEL=$T/kernel-profiles
mkdir -p "$T/etc/samba" "$T/root/usr/sbin"
touch "$T/root/usr/sbin/smbd"
cat > "$T/etc/samba/aouateos-shares.conf" <<'SH'
[media]
   path = /srv/media
[docs]
   path = /srv/my docs/
[bad]
   path = /srv/*/x
[up]
   path = /srv/../etc
; path = /srv/commented
SH
A=$T/etc/apparmor.d
python3 "$TOOL" sync smbd >"$T/out" 2>&1 || no "sync failed: $(cat "$T/out")"
grep -q "flags=(complain)" "$A/aouateos-smbd" && ok "first sync is log-only (complain)" || no "default mode"
grep -q '^profile aouateos-smbd /usr/sbin/smbd' "$A/aouateos-smbd" && ! grep -q '@FLAGS@' "$A/aouateos-smbd" && ok "profile rendered" || no "render"
grep -q '^"/srv/media/\*\*" rwkl,' "$A/aouateos/smbd-shares" && grep -q '^"/srv/my docs/\*\*" rwkl,' "$A/aouateos/smbd-shares" && ok "share folders become rules" || no "share rules"
! grep -q 'srv/\*\|etc\|commented' "$A/aouateos/smbd-shares" && ok "odd, relative and commented paths are not added" || no "unsafe path leaked"
grep -q "unusual characters" "$T/out" && ok "skipped path is reported" || no "skip report"
python3 "$TOOL" mode smbd enforce >/dev/null 2>&1; ! grep -q "flags=" "$A/aouateos-smbd" && grep -q "^smbd=enforce" "$T/etc/aouateos/apparmor.conf" && ok "enforce removes the complain flag and is remembered" || no "enforce"
python3 "$TOOL" sync smbd >/dev/null 2>&1; ! grep -q "flags=" "$A/aouateos-smbd" && ok "a later sync keeps the chosen mode" || no "sync kept mode"
python3 "$TOOL" mode smbd complain >/dev/null 2>&1; grep -q "flags=(complain)" "$A/aouateos-smbd" && ok "back to log-only" || no "complain again"
python3 "$TOOL" mode smbd off >/dev/null 2>&1; [ ! -e "$A/aouateos-smbd" ] && [ ! -e "$A/aouateos/smbd-shares" ] && ok "off removes the profile" || no "off"
python3 "$TOOL" mode smbd nonsense >/dev/null 2>&1 && no "bad mode accepted" || ok "bad mode refused"
python3 "$TOOL" mode nothing complain >/dev/null 2>&1 && no "bad service accepted" || ok "unknown service refused"
# another profile already in charge: step aside
python3 "$TOOL" mode smbd complain >/dev/null 2>&1; rm -f "$A/aouateos-smbd"; touch "$A/usr.sbin.smbd"
python3 "$TOOL" sync smbd 2>&1 | grep -q "leaving that profile in charge" && [ ! -e "$A/aouateos-smbd" ] && ok "steps aside for another smbd profile" || no "other profile"
rm -f "$A/usr.sbin.smbd"; rm -f "$T/root/usr/sbin/smbd"
python3 "$TOOL" sync smbd 2>&1 | grep -q "not installed" && ok "nothing to do when Samba is absent" || no "absent service"
touch "$T/root/usr/sbin/smbd"
# status and denials parsing
printf 'aouateos-smbd (complain)\nother (enforce)\n' > "$T/kernel-profiles"
python3 "$TOOL" status 2>&1 | grep -q "log only" && ok "status reads the kernel's view" || no "status"
out=$(python3 - "$TOOL" <<'PYEND'
import importlib.machinery, importlib.util, sys
l = importlib.machinery.SourceFileLoader("aa", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("aa", l)); l.exec_module(m)
txt = '''audit: type=1400 audit(1): apparmor="ALLOWED" operation="open" class="file" profile="aouateos-smbd" name="/opt/x" pid=1 comm="smbd" requested_mask="r"
apparmor="ALLOWED" operation="open" profile="aouateos-smbd" name="/opt/x"
apparmor="DENIED" operation="mknod" profile="aouateos-smbd" name="/srv/y"
apparmor="DENIED" operation="open" profile="someone-else" name="/z"
plain line'''
r = m.parse_denials(txt)
print("fine" if len(r) == 2 and r[0][1] == 2 and all(k[0] == "aouateos-smbd" for k, _ in r) else "BAD %r" % (r,))
PYEND
)
[ "$out" = fine ] && ok "denials are counted and limited to our profiles" || no "denials: $out"
# the smbd template parses as far as we can tell without apparmor_parser
if command -v apparmor_parser >/dev/null; then
    sed 's/@FLAGS@/flags=(complain)/' "$AOUATEOS_AA_SHARE/smbd.tpl" > "$T/p"
    apparmor_parser -Q -K "$T/p" >/dev/null 2>&1 && ok "apparmor_parser accepts the profile" || no "apparmor_parser rejects the profile"
fi
grep -q "ExecStartPre=-/usr/sbin/aouateos-apparmor sync smbd" "$ROOT/packaging/aouateos-nas/usr/lib/systemd/system/smbd.service.d/60-aouateos-apparmor.conf" && ok "Samba start keeps the profile in step" || no "drop-in"
exit $fail
