#!/bin/bash
# Convert the installer's ifupdown config to systemd-networkd with a host
# bridge (br0) on the primary NIC, so VMs can sit directly on the LAN.
# Keeps a static IP if the installer configured one, otherwise DHCP.
# Rolls back to ifupdown if br0 does not come up.
set -euo pipefail
# shellcheck source=../lib.sh
. /usr/lib/brenduhos/lib.sh

NETDIR=/etc/systemd/network
IFACES=/etc/network/interfaces
BACKUP="$BRENDUHOS_STATE/network-backup"

if [ -e "$NETDIR/10-br0.netdev" ]; then
    log "br0 already configured"
    exit 0
fi

nic=$(primary_iface)
[ -n "$nic" ] && [ "$nic" != br0 ] || { log "no physical NIC found"; exit 1; }
mac=$(cat "/sys/class/net/$nic/address")
log "primary NIC: $nic ($mac)"

# Static settings from the installer, if any.
addr="" mask="" gw="" dns=""
if [ -f "$IFACES" ]; then
    while read -r key val; do
        case "$key" in
            address) addr=$val ;;
            netmask) mask=$val ;;
            gateway) gw=$val ;;
            dns-nameservers) dns=$val ;;
        esac
    done < <(awk -v nic="$nic" '
        $1 == "iface" { inside = ($2 == nic && $4 == "static"); next }
        inside && NF >= 2 { k = $1; $1 = ""; sub(/^ /, ""); print k, $0 }
    ' "$IFACES")
fi

mask2cidr() {
    local IFS=. bits=0 o
    for o in $1; do
        case $o in
            255) bits=$((bits + 8)) ;; 254) bits=$((bits + 7)) ;;
            252) bits=$((bits + 6)) ;; 248) bits=$((bits + 5)) ;;
            240) bits=$((bits + 4)) ;; 224) bits=$((bits + 3)) ;;
            192) bits=$((bits + 2)) ;; 128) bits=$((bits + 1)) ;;
        esac
    done
    echo "$bits"
}
if [ -n "$addr" ] && [[ "$addr" != */* ]]; then
    addr="$addr/$(mask2cidr "${mask:-255.255.255.0}")"
fi

mkdir -p "$NETDIR" "$BACKUP"
cp -a "$IFACES" "$BACKUP/interfaces" 2>/dev/null || true
cp -P /etc/resolv.conf "$BACKUP/resolv.conf" 2>/dev/null || true

cat > "$NETDIR/10-br0.netdev" <<EOF
# Managed by BrenduhOS. Host bridge for VMs; keeps the NIC's MAC so the
# DHCP lease / router reservation stays the same.
[NetDev]
Name=br0
Kind=bridge
MACAddress=$mac
EOF

cat > "$NETDIR/20-uplink.network" <<EOF
# Managed by BrenduhOS.
[Match]
Name=$nic

[Network]
Bridge=br0
EOF

{
    echo "# Managed by BrenduhOS."
    echo "[Match]"
    echo "Name=br0"
    echo
    echo "[Network]"
    if [ -n "$addr" ]; then
        echo "Address=$addr"
        [ -n "$gw" ] && echo "Gateway=$gw"
        for d in $dns; do echo "DNS=$d"; done
    else
        echo "DHCP=yes"
    fi
    echo "IPv6AcceptRA=yes"
} > "$NETDIR/30-br0.network"

rollback() {
    log "br0 did not come up; rolling back to ifupdown"
    rm -f "$NETDIR/10-br0.netdev" "$NETDIR/20-uplink.network" "$NETDIR/30-br0.network"
    systemctl disable --now systemd-networkd.service systemd-networkd.socket >/dev/null 2>&1 || true
    ip link delete br0 2>/dev/null || true
    [ -f "$BACKUP/interfaces" ] && cp -a "$BACKUP/interfaces" "$IFACES"
    [ -e "$BACKUP/resolv.conf" ] && cp -P "$BACKUP/resolv.conf" /etc/resolv.conf
    systemctl enable --now networking.service || true
    # Don't fight the network on every boot; leave a marker and succeed.
    touch "$BRENDUHOS_STATE/network-fallback"
    exit 0
}

log "switching to systemd-networkd"
printf 'auto lo\niface lo inet loopback\n\nsource /etc/network/interfaces.d/*\n' > "$IFACES"
systemctl disable networking.service >/dev/null 2>&1 || true
systemctl stop networking.service || true
ip addr flush dev "$nic" || true

systemctl enable systemd-networkd.service systemd-resolved.service >/dev/null
systemctl restart systemd-resolved.service
systemctl restart systemd-networkd.service
# resolved runs with the stub listener off (port 53 is Pi-hole's), so
# point resolv.conf at the real upstream list it maintains.
ln -sf /run/systemd/resolve/resolv.conf /etc/resolv.conf

if /usr/lib/systemd/systemd-networkd-wait-online -i br0 --timeout=90; then
    log "br0 is up: $(primary_ipv4)"
else
    rollback
fi
