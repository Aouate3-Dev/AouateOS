#!/bin/bash
# aouateos-net team: NIC teaming (bond0 under br0) against a pretend network
# (fake /sys/class/net, fake systemd-networkd folder, stand-in systemctl/ip/systemd-run).
# Needs root (the tool checks), like the rest of the suite.
set -u
cd "$(dirname "$0")/.." || exit 1
[ "$(id -u)" = 0 ] || { echo "net-team-test: run as root (sudo)"; exit 0; }
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
fails=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fails=$((fails + 1)); }

mkdir -p "$T/bin" "$T/sys" "$T/net" "$T/state" "$T/lib"
sed "s#^AOUATEOS_STATE=.*#AOUATEOS_STATE=$T/state#" packaging/aouateos-base/usr/lib/aouateos/lib.sh > "$T/lib/lib.sh"
sed -e "s#/usr/lib/aouateos/lib.sh#$T/lib/lib.sh#" -e "s#^SELF=.*#SELF=$T/tool#" packaging/aouateos-base/usr/sbin/aouateos-net > "$T/tool"
chmod +x "$T/tool"

# Pretend machine: eno1 (in use, port of br0), eno2 (spare), wlan0 (Wi-Fi), a virtual tap.
mk() { mkdir -p "$T/sys/$1"; echo "$2" > "$T/sys/$1/address"; }
mk eno1 aa:bb:cc:00:00:01; mk eno2 aa:bb:cc:00:00:02; mk wlan0 aa:bb:cc:00:00:03; mk br0 aa:bb:cc:00:00:01; mk tap0 aa:bb:cc:00:00:04; mk eno3 aa:bb:cc:00:00:05
for n in eno1 eno2 eno3; do mkdir "$T/sys/$n/device"; done
mkdir "$T/sys/wlan0/device" "$T/sys/wlan0/wireless" "$T/sys/br0/bridge"
ln -s ../br0 "$T/sys/eno1/master"
mkdir "$T/sys/vbr"; ln -s ../vbr "$T/sys/eno3/master"     # eno3 belongs to some other bridge

# Stand-ins: the log shows what the tool asked the system to do.
cat > "$T/bin/systemctl" <<EOF
#!/bin/sh
echo "systemctl \$*" >> "$T/calls"
case "\$1" in is-active) exit 0 ;; esac
exit 0
EOF
cat > "$T/bin/ip" <<EOF
#!/bin/sh
echo "ip \$*" >> "$T/calls"
case "\$*" in *"-4 -o addr show dev br0"*) echo "2: br0 inet 10.0.0.5/24" ;; esac
exit 0
EOF
cat > "$T/bin/systemd-run" <<EOF
#!/bin/sh
echo "systemd-run \$*" >> "$T/calls"
case "\$*" in *aouateos-net-team-revert*) exit 0 ;; esac   # the timer for the automatic undo: arm only
while [ "\${1#--}" != "\$1" ]; do shift; done
"\$@"
EOF
cat > "$T/bin/networkctl" <<'EOF'
#!/bin/sh
exit 0
EOF
chmod +x "$T/bin/"*
export PATH="$T/bin:$PATH" AOUATEOS_NET_DIR="$T/net" AOUATEOS_NET_SYS="$T/sys"

# The single-NIC layout the installer writes.
printf '[NetDev]\nName=br0\nKind=bridge\nMACAddress=aa:bb:cc:00:00:01\n' > "$T/net/10-br0.netdev"
printf '[Match]\nName=eno1\n\n[Network]\nBridge=br0\n' > "$T/net/20-uplink.network"
printf '[Match]\nName=br0\n\n[Network]\nDHCP=yes\n' > "$T/net/30-br0.network"
cp "$T/net/20-uplink.network" "$T/orig-uplink"

refuse() { # description, args...
    local d=$1; shift
    if "$T/tool" team check-args "$@" >/dev/null 2>&1; then no "accepted: $d"; else ok "refused: $d"; fi
}
"$T/tool" team check-args active-backup eno1 eno2 >/dev/null 2>&1 && ok "accepts two wired ports incl. the one in use" || no "refused a good team"
"$T/tool" team check-args 802.3ad eno1 eno2 >/dev/null 2>&1 && ok "accepts LACP" || no "refused 802.3ad"
refuse "one port only" active-backup eno1
refuse "unknown mode" round-robin eno1 eno2
refuse "Wi-Fi port" active-backup eno1 wlan0
refuse "virtual port" active-backup eno1 tap0
refuse "port that doesn't exist" active-backup eno1 eno9
refuse "same port twice" active-backup eno1 eno1
refuse "port used by another bridge" active-backup eno1 eno3
refuse "team without the port we're connected through" active-backup eno2 eno3
refuse "injection in a name" active-backup eno1 'eno2;reboot'
refuse "path in a name" active-backup eno1 ../eno2

# Create (no automatic undo timer), as the panel would without --try.
: > "$T/calls"
out=$("$T/tool" team create active-backup eno1 eno2 2>&1) && ok "create runs" || no "create failed: $out"
[ -e "$T/net/11-bond0.netdev" ] && grep -q '^Kind=bond' "$T/net/11-bond0.netdev" && grep -q '^Mode=active-backup' "$T/net/11-bond0.netdev" && ok "bond0 device written" || no "bond0 netdev"
grep -q '^MACAddress=aa:bb:cc:00:00:01' "$T/net/11-bond0.netdev" && ok "bond keeps br0's MAC (same address after)" || no "bond MAC"
grep -q '^Name=eno1 eno2$' "$T/net/20-uplink.network" && grep -q '^Bond=bond0' "$T/net/20-uplink.network" && ok "both ports join the bond" || no "uplink file: $(cat "$T/net/20-uplink.network")"
grep -q '^Bridge=br0' "$T/net/21-bond0.network" && grep -q '^Name=bond0' "$T/net/21-bond0.network" && ok "bond is a port of br0" || no "bond network"
grep -q '^# origin=eno1' "$T/net/20-uplink.network" && ok "remembers the original single port" || no "origin"
cmp -s "$T/net/30-br0.network" <(printf '[Match]\nName=br0\n\n[Network]\nDHCP=yes\n') && ok "br0's address settings untouched" || no "30-br0 changed"
grep -q 'ip link set eno2 nomaster' "$T/calls" && grep -q 'systemctl restart systemd-networkd' "$T/calls" && ok "ports released and networkd restarted" || no "reload calls: $(cat "$T/calls")"
"$T/tool" status 2>/dev/null | grep -q '^team=yes' && "$T/tool" status | grep -q '^team_nics=eno1,eno2' && ok "status reports the team" || no "status"

# LACP variant and re-create over an existing team.
"$T/tool" team create 802.3ad eno1 eno2 >/dev/null 2>&1; sleep 0
grep -q '^Mode=802.3ad' "$T/net/11-bond0.netdev" && grep -q '^LACPTransmitRate=fast' "$T/net/11-bond0.netdev" && grep -q '^# origin=eno1' "$T/net/20-uplink.network" && ok "re-create switches mode and keeps the origin" || no "802.3ad"

# Remove: back to the single port.
"$T/tool" team remove >/dev/null 2>&1 && ok "remove runs" || no "remove failed"
[ ! -e "$T/net/11-bond0.netdev" ] && [ ! -e "$T/net/21-bond0.network" ] && ok "bond files gone" || no "bond files left"
cmp -s "$T/net/20-uplink.network" <(printf '# Managed by AouateOS.\n[Match]\nName=eno1\n\n[Network]\nBridge=br0\n') && ok "single port is a port of br0 again" || no "uplink after remove: $(cat "$T/net/20-uplink.network")"
grep -q 'ip link delete bond0' "$T/calls" && ok "bond0 deleted" || no "bond0 delete"
"$T/tool" team remove >/dev/null 2>&1 && no "remove with no team accepted" || ok "remove with no team refused"

# Automatic undo: create with --try, then undo restores the exact old files.
cp "$T/net/20-uplink.network" "$T/before-uplink"
"$T/tool" team create --try 60 active-backup eno1 eno2 >/dev/null 2>&1 && ok "create --try runs" || no "create --try"
[ -r "$T/state/net-team-pending" ] && "$T/tool" status | grep -q '^team_pending=' && ok "pending change is reported (with the seconds left)" || no "pending file"
"$T/tool" team create active-backup eno1 eno2 >/dev/null 2>&1 && no "second change while one is waiting accepted" || ok "second change refused while one is waiting"
"$T/tool" revert >/dev/null 2>&1 && ok "revert runs" || no "revert failed"
cmp -s "$T/net/20-uplink.network" "$T/before-uplink" && [ ! -e "$T/net/11-bond0.netdev" ] && ok "undo restores the single-port files" || no "undo left: $(ls "$T/net")"
[ ! -e "$T/state/net-team-pending" ] && ok "pending cleared" || no "pending left"
"$T/tool" team create --try 60 active-backup eno1 eno2 >/dev/null 2>&1; "$T/tool" confirm >/dev/null 2>&1
[ -e "$T/net/11-bond0.netdev" ] && [ ! -e "$T/state/net-team-pending" ] && ok "confirm keeps the team" || no "confirm"
"$T/tool" team create --try 5 active-backup eno1 eno2 >/dev/null 2>&1 && no "--try 5 accepted" || ok "--try under 20 s refused"

# Not on NetworkManager.
rm -f "$T/net/30-br0.network"
"$T/tool" team create active-backup eno1 eno2 >/dev/null 2>&1 && no "create accepted without networkd" || ok "refused when networkd doesn't run the LAN"

[ "$fails" = 0 ] && echo "net-team: all good" || { echo "net-team: $fails FAILED"; exit 1; }
