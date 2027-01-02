#!/bin/bash
# The unattended-install config reader: what it accepts, what it refuses, and that a
# refusal never leaves answers behind (a refused install must fall back to asking).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
SCRIPT=$PWD/iso/config/includes.installer/aouateos-autoconf.sh
TPL=$PWD/iso/config/includes.installer/aouateos.templates
fail=0
export AOUATEOS_TEMPLATES=$TPL AOUATEOS_NO_CONSOLE=1 AOUATEOS_NO_VERIFY=1
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

# Fake installer environment.
mkdir -p "$t/sys/nvme0n1" "$t/sys/sdb" "$t/sys/loop0" "$t/bin" "$t/out"
echo 0 > "$t/sys/nvme0n1/removable"; echo 1000000 > "$t/sys/nvme0n1/size"
echo 1 > "$t/sys/sdb/removable";     echo 1000000 > "$t/sys/sdb/size"
echo 0 > "$t/sys/loop0/removable";   echo 100 > "$t/sys/loop0/size"
echo "auto=true priority=critical aouateos.auto=1 ---" > "$t/cmdline"
printf '#!/bin/sh\ncat "$1" > "$AOUATEOS_TEST_OUT/selections"\n' > "$t/bin/setsel"
printf '#!/bin/sh\necho "$*" >> "$AOUATEOS_TEST_OUT/set"\n' > "$t/bin/setone"
chmod +x "$t/bin/setsel" "$t/bin/setone"

run() { # conf-file [extra env...]  -> prints exit code; selections in $t/out/selections
    rm -f "$t/out/"* "$t/tmp-"*
    mkdir -p "$t/auto"; rm -f "$t/auto/"*
    env AOUATEOS_TEST_OUT="$t/out" AOUATEOS_CMDLINE="$t/cmdline" AOUATEOS_CONF_FILE="$1" AOUATEOS_SYS="$t/sys" \
        AOUATEOS_TEMPLATES="$TPL" AOUATEOS_NO_LOADTEMPLATE=1 DEBCONF_SET_SELECTIONS="$t/bin/setsel" DEBCONF_SET="$t/bin/setone" \
        AOUATEOS_AUTO_DIR="$t/auto" "${@:2}" sh "$SCRIPT" >"$t/out.log" 2>&1
    echo $?
}
conf() { # writes $t/c.conf from stdin
    cat > "$t/c.conf"
}
good='AUTOINSTALL=yes
ERASE_DISK=yes
DISK=auto
HOSTNAME=getac1
USERNAME=chris
PASSWORD_HASH=$6$abc$Zx0/9.def
TIMEZONE=America/Los_Angeles
DESKTOP=xfce
EXTRAS=desktop-apps, rdp, touch
TOOLKITS=tablet, devtools
KERNEL=standard
BRAND_CODE=potato
AFTER_INSTALL=poweroff
FORCE_PASSWORD_CHANGE=yes'

# --- a good config ---
echo "$good" | conf
[ "$(run "$t/c.conf")" = 0 ] && ok "good config accepted" || bad "good config: $(cat "$t/out.log")"
S=$t/out/selections
grep -qx 'd-i partman-auto/disk string /dev/nvme0n1' "$S" && ok "DISK=auto picked the one internal disk" || bad "disk: $(cat "$S" 2>&1 | head -3)"
grep -qx 'd-i grub-installer/bootdev string /dev/nvme0n1' "$S" && ok "boot loader goes on that disk" || bad "bootdev"
grep -qx 'd-i netcfg/get_hostname string getac1' "$S" && grep -qx 'd-i passwd/username string chris' "$S" && ok "host and user" || bad "host/user"
grep -qF 'user-password-crypted password $6$abc$Zx0/9.def' "$S" && ok "password hash used" || bad "hash"
grep -qx 'aouateos aouateos/toolkits multiselect tablet, devtools' "$S" && grep -qx 'aouateos aouateos/brandcode string potato' "$S" && ok "toolkits and branding code" || bad "toolkits/brand"
grep -qx 'd-i debian-installer/exit/poweroff boolean true' "$S" && ok "poweroff after install" || bad "poweroff"
[ -f "$t/auto/aouateos-auto-hostname" ] && ok "host name recorded for the late_command" || bad "host name note"
[ -f "$t/auto/aouateos-auto-chage" ] && [ "$(cat "$t/auto/aouateos-auto-user")" = chris ] && ok "forced password change recorded" || bad "chage flag"
grep -q "debconf/priority critical" "$t/out/set" 2>/dev/null && ! grep -q "priority high" "$t/out/set" && ok "installer priority forced to critical on success" || bad "priority changed"

# --- a fixed address (the migration tool's "same IP after the reinstall") ---
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.22/24'; echo 'NET_GATEWAY=10.0.0.1'; echo 'NET_DNS="10.0.0.53 1.1.1.1"'; } | conf
[ "$(run "$t/c.conf")" = 0 ] && ok "fixed address accepted" || bad "fixed address: $(cat "$t/out.log")"
S=$t/out/selections
grep -qx 'd-i netcfg/get_ipaddress string 10.0.0.22' "$S" && grep -qx 'd-i netcfg/get_netmask string 255.255.255.0' "$S" && grep -qx 'd-i netcfg/get_gateway string 10.0.0.1' "$S" \
    && grep -qx 'd-i netcfg/get_nameservers string 10.0.0.53 1.1.1.1' "$S" && grep -qx 'd-i netcfg/disable_autoconfig boolean true' "$S" && ok "address, mask, gateway and DNS go to the installer" || bad "net lines: $(grep netcfg "$S")"
{ echo "$good"; echo 'NET_ADDRESS=172.16.5.9/20'; echo 'NET_GATEWAY=172.16.0.1'; } | conf
[ "$(run "$t/c.conf")" = 0 ] && grep -qx 'd-i netcfg/get_netmask string 255.255.240.0' "$t/out/selections" && grep -qx 'd-i netcfg/get_nameservers string 172.16.0.1' "$t/out/selections" && ok "a /20 becomes 255.255.240.0; DNS defaults to the gateway" || bad "mask/dns default"
echo "$good" | conf
[ "$(run "$t/c.conf")" = 0 ] && ! grep -q 'netcfg/get_ipaddress\|disable_autoconfig' "$t/out/selections" && ok "no address set: the installer still uses DHCP" || bad "net lines without NET_ADDRESS"

# --- plain password with odd characters, CRLF, quotes ---
printf 'AUTOINSTALL=yes\r\nERASE_DISK=yes\r\nDISK=auto\r\nUSERNAME=u1\r\nPASSWORD="p@ss w0rd#$x"\r\n' > "$t/c.conf"
[ "$(run "$t/c.conf")" = 0 ] && grep -qx 'd-i passwd/user-password password p@ss w0rd#$x' "$t/out/selections" && ok "odd password kept exactly; CRLF and quotes handled" || bad "odd password: $(cat "$t/out.log") $(grep password "$t/out/selections")"

# --- refusals: every one must leave NO answers and drop to the asking installer ---
refuse() { # description
    rc=$(run "$t/c.conf")
    if [ "$rc" = 0 ] && [ ! -e "$t/out/selections" ] && grep -q 'debconf/priority high' "$t/out/set" 2>/dev/null; then ok "refused: $1"; else bad "NOT refused: $1 (rc=$rc, $(cat "$t/out.log" | tail -1))"; fi
}
sed 's/^AUTOINSTALL=yes/AUTOINSTALL=no/' <<<"$good" | conf; refuse "AUTOINSTALL=no"
{ echo "ERASE_DISK=yes"; echo "$good"; } | conf; refuse "AUTOINSTALL not the first setting"
sed 's/^ERASE_DISK=yes/ERASE_DISK=no/' <<<"$good" | conf; refuse "ERASE_DISK not yes"
sed '/^ERASE_DISK/d' <<<"$good" | conf; refuse "ERASE_DISK missing"
sed '/^PASSWORD_HASH/d' <<<"$good" | conf; refuse "no password at all"
sed 's/^PASSWORD_HASH=.*/PASSWORD_HASH=hunter2/' <<<"$good" | conf; refuse "malformed password hash"
sed 's/^USERNAME=.*/USERNAME=root/' <<<"$good" | conf; refuse "user root"
sed 's/^USERNAME=.*/USERNAME=Chris Smith/' <<<"$good" | conf; refuse "bad user name"
sed 's/^HOSTNAME=.*/HOSTNAME=bad host/' <<<"$good" | conf; refuse "bad host name"
sed 's/^DESKTOP=.*/DESKTOP=gnome/' <<<"$good" | conf; refuse "unknown desktop"
sed 's/^TOOLKITS=.*/TOOLKITS=tablet, evil/' <<<"$good" | conf; refuse "unknown toolkit"
sed 's/^EXTRAS=.*/EXTRAS=steam;reboot/' <<<"$good" | conf; refuse "junk in extras"
sed 's/^TIMEZONE=.*/TIMEZONE=..\/..\/etc/' <<<"$good" | conf; refuse "bad time zone"
sed 's/^KERNEL=.*/KERNEL=custom/' <<<"$good" | conf; refuse "unknown kernel"
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.300/24'; echo 'NET_GATEWAY=10.0.0.1'; } | conf; refuse "address with a part above 255"
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.22'; echo 'NET_GATEWAY=10.0.0.1'; } | conf; refuse "address without a prefix length"
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.22/24'; } | conf; refuse "address without a gateway"
{ echo "$good"; echo 'NET_GATEWAY=10.0.0.1'; } | conf; refuse "gateway without an address"
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.22/24'; echo 'NET_GATEWAY=10.0.0.1'; echo 'NET_DNS=1.1.1.1; reboot'; } | conf; refuse "junk in NET_DNS"
{ echo "$good"; echo 'NET_ADDRESS=10.0.0.22/31'; echo 'NET_GATEWAY=10.0.0.1'; } | conf; refuse "prefix outside 8 to 30"
sed 's/^DISK=.*/DISK=/' <<<"$good" | conf; refuse "no disk named"
sed 's|^DISK=.*|DISK=/dev/sda; rm -rf /|' <<<"$good" | conf; refuse "shell characters in DISK"
sed 's|^DISK=.*|DISK=/dev/aouateos-no-such-disk|' <<<"$good" | conf; refuse "named disk that does not exist"
echo "hello" > "$t/c.conf"; refuse "garbage file"
: > "$t/c.conf"; refuse "empty file"
# two internal disks: DISK=auto must refuse
mkdir -p "$t/sys/sda"; echo 0 > "$t/sys/sda/removable"; echo 5000 > "$t/sys/sda/size"
echo "$good" | conf; refuse "DISK=auto with two internal disks"
rm -rf "$t/sys/sda" "$t/sys/nvme0n1"
echo "$good" | conf; refuse "DISK=auto with no internal disk (only a USB stick)"
mkdir -p "$t/sys/nvme0n1"; echo 0 > "$t/sys/nvme0n1/removable"; echo 1000000 > "$t/sys/nvme0n1/size"

# --- a named disk that holds data needs its serial number ---
mkdir -p "$t/dev/dev" "$t/sys/nvme0n1/nvme0n1p1" "$t/sys/nvme0n1/device"; : > "$t/dev/dev/nvme0n1"; echo "SER123ABC" > "$t/sys/nvme0n1/device/serial"
namedconf() { sed 's|^DISK=.*|DISK=/dev/nvme0n1|' <<<"$good"; [ -z "${1:-}" ] || echo "CONFIRM_SERIAL=$1"; }
nrefused() { rc=$(run "$t/c.conf" "$@"); [ "$rc" = 0 ] && [ ! -e "$t/out/selections" ] && grep -q 'debconf/priority high' "$t/out/set" 2>/dev/null; }
namedconf | conf; nrefused AOUATEOS_DEVROOT="$t/dev" && grep -q 'CONFIRM_SERIAL=SER123ABC' "$t/out.log" && ok "named disk with partitions and no serial: refused, and the log says which serial to use" || bad "no-serial case: $(tail -2 "$t/out.log")"
namedconf WRONG999 | conf; nrefused AOUATEOS_DEVROOT="$t/dev" && grep -q 'does not match' "$t/out.log" && ok "wrong serial: refused" || bad "wrong serial: $(tail -2 "$t/out.log")"
namedconf ser123abc | conf; [ "$(run "$t/c.conf" AOUATEOS_DEVROOT="$t/dev")" = 0 ] && grep -qx 'd-i partman-auto/disk string /dev/nvme0n1' "$t/out/selections" && ok "right serial (any case): installs on the named disk" || bad "right serial: $(tail -2 "$t/out.log")"
rmdir "$t/sys/nvme0n1/nvme0n1p1"
namedconf | conf; [ "$(run "$t/c.conf" AOUATEOS_DEVROOT="$t/dev")" = 0 ] && ok "named empty disk: no serial needed" || bad "empty named disk: $(tail -2 "$t/out.log")"
namedconf WRONG999 | conf; nrefused AOUATEOS_DEVROOT="$t/dev" && ok "a wrong serial is refused even on an empty disk" || bad "wrong serial on empty disk accepted"
rm -f "$t/sys/nvme0n1/device/serial"; namedconf X1 | conf; nrefused AOUATEOS_DEVROOT="$t/dev" && ok "serial given but the disk reports none: refused" || bad "accepted with no disk serial"
rm -rf "$t/sys/nvme0n1/device"

# --- not asked to run ---
echo "auto=true priority=critical ---" > "$t/cmdline"
echo "$good" | conf
[ "$(run "$t/c.conf")" = 0 ] && [ ! -e "$t/out/selections" ] && [ ! -e "$t/out/set" ] && ok "does nothing without aouateos.auto=1" || bad "ran without the boot flag"
echo "auto=true aouateos.auto=1 ---" > "$t/cmdline"

# --- no settings file on any medium: look (and retry), then fall back to asking ---
rm -f "$t/out/"*; mkdir -p "$t/auto"
env AOUATEOS_TEST_OUT="$t/out" AOUATEOS_CMDLINE="$t/cmdline" AOUATEOS_SYS="$t/sys" AOUATEOS_TEMPLATES="$TPL" AOUATEOS_NO_LOADTEMPLATE=1 \
    AOUATEOS_FIND_TRIES=2 DEBCONF_SET_SELECTIONS="$t/bin/setsel" DEBCONF_SET="$t/bin/setone" AOUATEOS_AUTO_DIR="$t/auto" sh "$SCRIPT" >"$t/out.log" 2>&1
if [ ! -e "$t/out/selections" ] && grep -q 'debconf/priority high' "$t/out/set" 2>/dev/null && grep -q 'not found on the install medium' "$t/out.log"; then ok "no settings file on the medium: falls back to the normal installer"; else bad "missing medium: $(tail -2 "$t/out.log")"; fi

# --- the --check mode used by make-unattended-iso.sh ---
echo "$good" | conf
out=$(sh "$SCRIPT" --check "$t/c.conf" 2>&1); rc=$?
[ "$rc" = 0 ] && case "$out" in *"would erase the one internal disk"*) true ;; *) false ;; esac && ok "--check reports the plan" || bad "--check: $out"
sed 's|^DISK=.*|DISK=/dev/disk/by-id/nvme-X_1|' <<<"$good" | conf
sh "$SCRIPT" --check "$t/c.conf" >/dev/null 2>&1 && ok "--check accepts a named disk" || bad "--check named disk"
sh "$SCRIPT" --check "$PWD/iso/aouateos-install.conf.example" >/dev/null 2>&1 && bad "example file must not be on by default" || ok "example file ships with AUTOINSTALL=no"
sed -e 's/^AUTOINSTALL=no/AUTOINSTALL=yes/' -e 's/^ERASE_DISK=no/ERASE_DISK=yes/' -e 's/^PASSWORD=$/PASSWORD=testpass1/' iso/aouateos-install.conf.example > "$t/c.conf"
sh "$SCRIPT" --check "$t/c.conf" >/dev/null 2>&1 && ok "the example file is valid once switched on" || bad "example invalid: $(sh "$SCRIPT" --check "$t/c.conf" 2>&1 | tail -1)"

[ "$fail" = 0 ] && echo "autoinstall checks ok"
exit "$fail"
