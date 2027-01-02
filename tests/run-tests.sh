#!/usr/bin/env bash
# Static checks that run anywhere (CI or a dev box). Checks whose tool is
# missing are reported as SKIP rather than failing.
export PYTHONDONTWRITEBYTECODE=1
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 1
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
    if dpkg-deb -c "$deb" | awk '$1 ~ /^-/ && $6 ~ /\/(usr\/sbin|usr\/bin|firstboot\.d)\/./ && $1 !~ /^-rwx/ {print; e=1} END {exit !e}' >/dev/null; then
        bad "$n has non-executable scripts"
    fi
done
pass "control fields and permissions"

echo "== web panel (Go)"
if have go; then
    if (cd panel && test -z "$(gofmt -l .)" && go vet ./... && go test ./... >/tmp/gotest.log 2>&1); then
        pass "gofmt, go vet, go test"
    else
        bad "panel Go checks"; cat /tmp/gotest.log 2>/dev/null
    fi
else
    skip "panel Go checks" "go not installed"
fi

echo "== network tool input checks"
nettool=$(mktemp)
sed "s#/usr/lib/aouateos/lib.sh#$PWD/packaging/aouateos-base/usr/lib/aouateos/lib.sh#" packaging/aouateos-base/usr/sbin/aouateos-net > "$nettool"
chmod +x "$nettool"
netfail=0
while IFS='|' read -r want a g d; do
    [ -n "$want" ] || continue
    if [ "$want" = ok ]; then
        "$nettool" check-args static "$a" "$g" "$d" >/dev/null 2>&1 || { bad "aouateos-net refused good input: $a $g $d"; netfail=1; }
    else
        "$nettool" check-args static "$a" "$g" "$d" >/dev/null 2>&1 && { bad "aouateos-net accepted bad input: $a $g $d"; netfail=1; }
    fi
done <<'CASES'
ok|192.168.1.20/24|192.168.1.1|1.1.1.1 9.9.9.9
ok|10.0.0.5/8|10.0.0.1|10.0.0.1
ok|172.16.5.9/20|172.16.15.254|8.8.8.8
no|192.168.1.20|192.168.1.1|1.1.1.1
no|192.168.1.20/33|192.168.1.1|1.1.1.1
no|192.168.1.256/24|192.168.1.1|1.1.1.1
no|192.168.1.20/24|192.168.2.1|1.1.1.1
no|192.168.1.20/24|192.168.1.20|1.1.1.1
no|192.168.1.20/24|192.168.1.1|
no|192.168.1.20/24|192.168.1.1|1.1.1.1 2.2.2.2 3.3.3.3 4.4.4.4
no|192.168.1.20/24;reboot|192.168.1.1|1.1.1.1
no|192.168.1.20/24|192.168.1.1|$(id)
CASES
"$nettool" check-args dhcp >/dev/null 2>&1 || { bad "aouateos-net refused dhcp"; netfail=1; }
"$nettool" check-args bogus >/dev/null 2>&1 && { bad "aouateos-net accepted a bad mode"; netfail=1; }
rm -f "$nettool"
[ "$netfail" = 0 ] && pass "aouateos-net validates addresses, gateways and DNS"

echo "== web names tool input checks"
proxyfail=0
proxytool=packaging/aouateos-base/usr/sbin/aouateos-proxy
while IFS='|' read -r want n t; do
    [ -n "$want" ] || continue
    if [ "$want" = ok ]; then
        bash "$proxytool" check-args "$n" "$t" >/dev/null 2>&1 || { bad "aouateos-proxy refused good input: $n $t"; proxyfail=1; }
    else
        bash "$proxytool" check-args "$n" "$t" >/dev/null 2>&1 && { bad "aouateos-proxy accepted bad input: $n $t"; proxyfail=1; }
    fi
done <<'CASES'
ok|plex|127.0.0.1:32400
ok|my-app|https://nas.lan:8443
ok|a|http://host:80
no|Plex|127.0.0.1:32400
no|a_b|127.0.0.1:32400
no|-x|127.0.0.1:32400
no|plex|127.0.0.1
no|plex|127.0.0.1:0
no|plex|127.0.0.1:70000
no|plex|127.0.0.1:80/x
no|plex|host:80;rm
no|plex|ftp://host:80
CASES
[ "$proxyfail" = 0 ] && pass "aouateos-proxy validates names and targets"

echo "== unattended install answers every question"
qfail=0
for q in $(sed -n 's/^Template: //p' iso/config/includes.installer/aouateos.templates); do
    for prof in headless desktop; do
        [ "$q" = aouateos/gamer-autologin ] && [ "$prof" = headless ] && continue
        [ "$q" = aouateos/wifi-invalid ] && continue   # an error dialog, not a question
        [ "$q" = aouateos/brandcode-invalid ] && continue   # an error dialog, not a question
        grep -q "^aouateos $q " "tests/preseed/$prof.cfg" || { bad "tests/preseed/$prof.cfg doesn't answer $q (the e2e install would wait forever)"; qfail=1; }
    done
done
[ "$qfail" = 0 ] && pass "e2e preseeds answer every installer question"

echo "== branding"
if out=$(python3 tests/check-branding.py 2>&1); then pass "os-release, boot theme, splash and wallpaper files"; else bad "branding files: $out"; fi

echo "== shell scripts"
mapfile -t scripts < <(grep -rlE '^#!(/usr/bin/env bash|/bin/bash|/bin/sh)' packaging scripts tests iso/auto iso/config/hooks iso/config/includes.installer | grep -v '/build/')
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

echo "== python"
mapfile -t pys < <(grep -rlE '^#!/usr/bin/(env )?python3' packaging)
for p in "${pys[@]}"; do python3 -c "import ast,sys; ast.parse(open(sys.argv[1]).read())" "$p" || bad "python syntax $p"; done
pass "python syntax (${#pys[@]} files)"
# Desktop Settings app: its logic and layout code with GTK stood in for, and
# the user-accounts helper against fake account files.
if out=$(python3 -I tests/settings-app-test.py 2>&1); then pass "settings app (no display)"; else bad "settings app: $out"; fi
if out=$(timeout 60 tests/sources-test.sh 2>&1); then pass "software sources"; else bad "software sources: $out"; fi
if out=$(timeout 60 tests/theme-test.sh 2>&1); then pass "dark mode switch"; else bad "dark mode switch: $out"; fi
if out=$(timeout 60 tests/start-icon-test.sh 2>&1); then pass "start menu icon"; else bad "start menu icon: $out"; fi
if out=$(timeout 60 tests/dictate-test.sh 2>&1); then pass "voice typing, window keys, webcam launcher"; else bad "voice typing: $out"; fi
if out=$(timeout 60 tests/perf-test.sh 2>&1); then pass "performance tuning"; else bad "performance tuning: $out"; fi
if out=$(python3 -I tests/obd-test.py </dev/null 2>&1); then pass "OBD2 scanner logic"; else bad "OBD2 scanner: $out"; fi
if out=$(timeout 30 tests/bmw-test.sh 2>&1); then pass "BMW cable and Wine helper"; else bad "BMW helper: $out"; fi
if out=$(timeout 60 tests/preflight-test.sh 2>&1); then pass "ISO build preflight"; else bad "ISO build preflight: $out"; fi
if out=$(timeout 60 tests/tablet-test.sh 2>&1); then pass "tablet LTE, RFID and rotation helpers"; else bad "tablet helpers: $out"; fi
if out=$(timeout 60 python3 tests/touch-osk-test.py 2>&1); then pass "touch long-press, keyboard button"; else bad "touch long-press, keyboard button: $out"; fi
if out=$(timeout 60 tests/update-tray-test.sh 2>&1); then pass "update notifier"; else bad "update notifier: $out"; fi
if out=$(timeout 60 tests/tailscale-test.sh 2>&1); then pass "tailscale sign-in link"; else bad "tailscale sign-in link: $out"; fi
if out=$(timeout 90 tests/pin-test.sh 2>&1); then pass "login PIN"; else bad "login PIN: $out"; fi
if out=$(timeout 60 tests/start-test.sh 2>&1); then pass "tile Start menu"; else bad "tile Start menu: $out"; fi
if out=$(timeout 60 tests/rfid-test.sh 2>&1); then pass "RFID reading, writing and copying"; else bad "RFID: $out"; fi
if out=$(timeout 60 tests/firstboot-test.sh 2>&1); then pass "first-boot back-off"; else bad "first-boot back-off: $out"; fi
if out=$(timeout 60 tests/screen-test.sh 2>&1); then pass "remote screen (KVM in the browser)"; else bad "remote screen: $out"; fi
if out=$(timeout 120 tests/disk-test.sh 2>&1); then pass "disks: mount, format, rescan"; else bad "disks: $out"; fi
if out=$(timeout 120 tests/support-test.sh 2>&1); then pass "support bundle (secrets blanked, last five kept)"; else bad "support bundle: $out"; fi
if out=$(timeout 60 tests/recovery-test.sh 2>&1); then pass "recovery tool (network, firewall, panel, 2FA, rollback, mounts)"; else bad "recovery tool: $out"; fi
if out=$(timeout 90 tests/notify-test.sh 2>&1); then pass "alerts: phone, webhook and email delivery"; else bad "alerts: $out"; fi
if out=$(timeout 60 tests/secreport-test.sh 2>&1); then pass "security report (Lynis + debsecan)"; else bad "security report: $out"; fi
if out=$(timeout 60 tests/smartd-test.sh 2>&1); then pass "drive monitoring setup (smartd)"; else bad "smartd: $out"; fi
if out=$(timeout 120 python3 -I tests/spindown-test.py 2>&1); then pass "drive spin-down (SATA timer, SAS idle watcher)"; else bad "spin-down: $out"; fi
if out=$(timeout 90 tests/net-team-test.sh 2>&1); then pass "NIC teaming (bond under br0, undo)"; else bad "NIC teaming: $out"; fi
if out=$(timeout 240 python3 -I tests/migrate-test.py 2>&1); then pass "migration tool (drive matching, IP, Plex, secrets)"; else bad "migration tool: $out"; fi
if out=$(timeout 60 tests/apparmor-test.sh 2>&1); then pass "AppArmor profiles"; else bad "AppArmor profiles: $out"; fi
if out=$(timeout 60 tests/greeter-test.sh 2>&1); then pass "PIN login screen"; else bad "PIN login screen: $out"; fi
if out=$(timeout 30 tests/early-kms-test.sh 2>&1); then pass "early screen driver"; else bad "early screen driver: $out"; fi
if out=$(timeout 30 tests/exec-bits-test.sh 2>&1); then pass "executable bits"; else bad "executable bits: $out"; fi
if out=$(timeout 60 python3 packaging/aouateos-base/usr/lib/aouateos/powertune.py --selftest 2>&1); then pass "power button tune"; else bad "power button tune: $out"; fi
if out=$(timeout 60 tests/buttons-test.sh 2>&1); then pass "hardware buttons"; else bad "hardware buttons: $out"; fi
if out=$(timeout 60 tests/brand-test.sh 2>&1); then pass "branding codes and brands"; else bad "branding codes: $out"; fi
if out=$(timeout 120 tests/autoinstall-test.sh 2>&1); then pass "unattended install config"; else bad "unattended install config: $out"; fi
if out=$(timeout 120 tests/wizard-test.sh 2>&1); then pass "ISO builder wizard"; else bad "ISO builder wizard: $out"; fi
if out=$(timeout 120 tests/offline-test.sh 2>&1); then pass "offline install (package set, switch)"; else bad "offline install: $out"; fi
if out=$(timeout 60 tests/kernel-test.sh 2>&1); then pass "kernel choice"; else bad "kernel choice: $out"; fi
if out=$(timeout 60 tests/grub-quiet-test.sh 2>&1); then pass "quiet GRUB menu"; else bad "quiet GRUB menu: $out"; fi
if out=$(timeout 60 tests/ipoverlay-test.sh 2>&1); then pass "ip overlay"; else bad "ip overlay: $out"; fi
if out=$(timeout 60 tests/fortune-test.sh 2>&1); then pass "login fortune"; else bad "login fortune: $out"; fi
if out=$(timeout 60 tests/discord-install-test.sh 2>&1); then pass "discord installer"; else bad "discord installer: $out"; fi
if out=$(timeout 60 tests/gamecheck-test.sh 2>&1); then pass "game check"; else bad "game check: $out"; fi
if [ "$(id -u)" = 0 ]; then
    if out=$(timeout 60 tests/users-helper-test.sh 2>&1); then pass "user accounts helper"; else bad "user accounts helper: $out"; fi
    if out=$(timeout 60 tests/fingerprint-test.sh 2>&1); then pass "fingerprint tool"; else bad "fingerprint tool: $out"; fi
    if out=$(timeout 120 tests/autoupdate-test.sh 2>&1); then pass "auto-update channels"; else bad "auto-update channels: $out"; fi
    if out=$(timeout 60 tests/wol-test.sh 2>&1); then pass "wake-on-lan"; else bad "wake-on-lan: $out"; fi
    if out=$(timeout 60 python3 -I tests/installer-test.py 2>&1); then pass "graphical installer config"; else bad "graphical installer config: $out"; fi
    if out=$(timeout 60 tests/proxy-mode-test.sh 2>&1); then pass "web names public mode"; else bad "web names public mode: $out"; fi
    if out=$(timeout 60 tests/schedule-test.sh 2>&1); then pass "scheduled tasks"; else bad "scheduled tasks: $out"; fi
    if out=$(timeout 60 tests/claude-repo-test.sh 2>&1); then pass "claude desktop repo key"; else bad "claude desktop repo key: $out"; fi
    if out=$(timeout 60 tests/hw-power-test.sh 2>&1); then pass "laptop power settings"; else bad "laptop power settings: $out"; fi
else
    skip "user accounts helper" "needs root"
fi
# Touch calibration maths: recover a known distortion from simulated taps.
if python3 - packaging/aouateos-desktop/usr/bin/aouateos-touch-calibrate <<'PY'
import importlib.machinery, importlib.util, random, sys
loader = importlib.machinery.SourceFileLoader("cal", sys.argv[1])
spec = importlib.util.spec_from_loader("cal", loader); cal = importlib.util.module_from_spec(spec); loader.exec_module(cal)
true = [0.95, 0.03, 0.02, -0.02, 1.04, -0.03]          # raw -> screen
a, b, c, d, e, f = true
det = a * e - b * d
def raw_for(tx, ty):                                       # invert to simulate where a tap reads
    x, y = tx - c, ty - f
    return ((e * x - b * y) / det, (-d * x + a * y) / det)
random.seed(1)
meas = [tuple(v + random.uniform(-0.002, 0.002) for v in raw_for(*t)) for t in cal.TARGETS]
m = cal.fit_affine(meas, cal.TARGETS)
assert all(abs(p - q) < 0.02 for p, q in zip(m, true)), m
assert cal.sane(m) and cal.max_error(m, meas, cal.TARGETS) < 0.01
ident = cal.fit_affine(cal.TARGETS, cal.TARGETS)
assert all(abs(p - q) < 1e-9 for p, q in zip(ident, cal.IDENTITY)), ident
bad = list(meas); bad[2] = (0.1, 0.1)                       # a missed tap
assert cal.max_error(cal.fit_affine(bad, cal.TARGETS), bad, cal.TARGETS) > 0.05
PY
then pass "touch calibration maths"; else bad "touch calibration maths"; fi

echo "== firewall"
if have nft; then
    tmp=$(mktemp -d)
    base=packaging/aouateos-base/usr/lib/aouateos/firewall
    cat packaging/*/usr/lib/aouateos/firewall/available/*.nft > "$tmp/all-presets.nft"
    sed "s|/etc/aouateos/firewall.d/\*.nft|$tmp/all-presets.nft|" "$base/main.nft" > "$tmp/main.nft"
    sed "s|/etc/aouateos/firewall.d/\*.nft|$tmp/none/*.nft|" "$base/main.nft" > "$tmp/empty.nft"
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
    sed "s|/etc/samba/aouateos-shares.conf|$tmp/shares.conf|" \
        packaging/aouateos-nas/usr/share/aouateos/samba/smb.conf > "$tmp/smb.conf"
    # The [media] share exactly as first boot writes it.
    sed -n "/<<'SHARE'/,/^SHARE/p" packaging/aouateos-nas/usr/lib/aouateos/firstboot.d/20-media-share.sh \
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

# The installer splits Choices on commas; a comma inside a label shifts
# every later menu entry onto the wrong value.
if python3 - iso/config/includes.installer/aouateos.templates <<'PY'
import re, sys
bad = 0
for block in open(sys.argv[1]).read().split("\n\n"):
    c = re.search(r"^Choices-C: (.*)$", block, re.M)
    l = re.search(r"^Choices: (.*)$", block, re.M)
    if c and l:
        n1 = len(re.split(r"(?<!\\), ", c.group(1)))
        n2 = len(re.split(r"(?<!\\), ", l.group(1)))
        if n1 != n2:
            print("template choices mismatch: %d values, %d labels" % (n1, n2)); bad = 1
sys.exit(bad)
PY
then pass "installer menu labels match values"; else bad "installer menu labels match values"; fi

echo "== boot speed"
dropin=packaging/aouateos-desktop/usr/lib/systemd/system/NetworkManager-wait-online.service.d/10-aouateos.conf
if grep -q '^ExecStart=/usr/bin/nm-online -s -q --timeout=10$' "$dropin" 2>/dev/null; then pass "network wait at boot is capped at 10 s"; else bad "NetworkManager wait-online drop-in missing or wrong"; fi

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
