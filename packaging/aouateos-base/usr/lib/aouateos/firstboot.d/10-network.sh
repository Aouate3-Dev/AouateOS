#!/bin/bash
# Convert the installer's ifupdown config to systemd-networkd with a host
# bridge (br0) on the primary NIC, so VMs can sit directly on the LAN.
# Keeps a static IP if the installer configured one, otherwise DHCP.
# Rolls back to ifupdown if br0 does not come up.
set -euo pipefail
# shellcheck source=../lib.sh
. /usr/lib/aouateos/lib.sh

NETDIR=/etc/systemd/network
IFACES=/etc/network/interfaces
BACKUP="$AOUATEOS_STATE/network-backup"

if [ -e "$NETDIR/10-br0.netdev" ]; then
    log "br0 already configured"
    exit 0
fi

# A Wi-Fi login chosen in the installer: give it time to connect, so the
# Wi-Fi link (not an unplugged cable port) is picked as the primary one.
if grep -qs '^[[:space:]]*wpa-ssid' "$IFACES"; then
    for _ in $(seq 1 30); do [ -n "$(ip -o -4 route show default 2>/dev/null)" ] && break; sleep 2; done
fi
nic=$(primary_iface)
[ -n "$nic" ] && [ "$nic" != br0 ] || { log "no physical NIC found"; exit 1; }
# Wi-Fi can't be bridged. Let NetworkManager run the link; VMs use the NAT network.
if [ -d "/sys/class/net/$nic/wireless" ] || [ -d "/sys/class/net/$nic/phy80211" ]; then
    log "primary NIC $nic is Wi-Fi: no bridge; NetworkManager takes over"
    if /usr/sbin/aouateos-wifi adopt "$nic"; then
        touch "$AOUATEOS_STATE/network-wifi"
        for _ in $(seq 1 30); do [ -n "$(primary_ipv4)" ] && break; sleep 2; done
        log "Wi-Fi is up: $(primary_ipv4)"
        exit 0
    fi
    log "Wi-Fi handover failed; leaving the installer's network config"
    exit 0
fi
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
# The installer keeps static DNS servers in resolv.conf, not interfaces.
if [ -n "$addr" ] && [ -z "$dns" ]; then
    dns=$(awk '$1 == "nameserver" && $2 !~ /^127\./ {print $2}' /etc/resolv.conf 2>/dev/null | xargs)
    dns=${dns:-1.1.1.1 9.9.9.9}
fi
if [ -n "$addr" ] && [[ "$addr" != */* ]]; then
    addr="$addr/$(mask2cidr "${mask:-255.255.255.0}")"
fi

mkdir -p "$NETDIR" "$BACKUP"
cp -a "$IFACES" "$BACKUP/interfaces" 2>/dev/null || true
cp -P /etc/resolv.conf "$BACKUP/resolv.conf" 2>/dev/null || true

cat > "$NETDIR/10-br0.netdev" <<EOF
# Managed by AouateOS. Host bridge for VMs; keeps the NIC's MAC (and the
# DHCP client identifies by MAC) so the router gives the same address.
[NetDev]
Name=br0
Kind=bridge
MACAddress=$mac
EOF

cat > "$NETDIR/20-uplink.network" <<EOF
# Managed by AouateOS.
[Match]
Name=$nic

[Network]
Bridge=br0
EOF

{
    echo "# Managed by AouateOS."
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
    if [ -z "$addr" ]; then
        # Identify by MAC like the installer's DHCP client did, so the router
        # hands out the same address (and MAC reservations keep working).
        echo
        echo "[DHCPv4]"
        echo "ClientIdentifier=mac"
    fi
} > "$NETDIR/30-br0.network"

rollback() {
    log "br0 did not come up; rolling back to ifupdown"
    rm -f "$NETDIR/10-br0.netdev" "$NETDIR/20-uplink.network" "$NETDIR/30-br0.network" \
        /etc/NetworkManager/conf.d/90-aouateos-bridge.conf
    systemctl disable --now systemd-networkd.service systemd-networkd.socket >/dev/null 2>&1 || true
    ip link delete br0 2>/dev/null || true
    [ -f "$BACKUP/interfaces" ] && cp -a "$BACKUP/interfaces" "$IFACES"
    # Let the DHCP client write a plain resolv.conf again.
    rm -f /etc/resolv.conf
    [ -f "$BACKUP/resolv.conf" ] && [ ! -L "$BACKUP/resolv.conf" ] && cp "$BACKUP/resolv.conf" /etc/resolv.conf
    systemctl enable --now networking.service || true
    # Don't fight the network on every boot; leave a marker and succeed.
    touch "$AOUATEOS_STATE/network-fallback"
    exit 0
}

log "switching to systemd-networkd"
# Take the NIC down with the installer's config while it still exists, so
# its DHCP client (dhcpcd or dhclient) lets go. A client left running would
# put the address and default route back on the NIC, now a bridge port,
# and outbound traffic would fail with "no route to host".
ifdown --force "$nic" >/dev/null 2>&1 || true
systemctl stop "ifup@$nic.service" >/dev/null 2>&1 || true
printf 'auto lo\niface lo inet loopback\n\nsource /etc/network/interfaces.d/*\n' > "$IFACES"
systemctl disable networking.service >/dev/null 2>&1 || true
systemctl stop networking.service || true
pkill -f "dhcpcd.*$nic" 2>/dev/null || true
pkill -f "dhclient.*$nic" 2>/dev/null || true
systemctl disable --now dhcpcd.service >/dev/null 2>&1 || true
ip addr flush dev "$nic" || true
ip route flush dev "$nic" 2>/dev/null || true

# NetworkManager (desktop installs) must leave the bridge and its ports
# alone, or it starts its own DHCP on the NIC with the same result.
mkdir -p /etc/NetworkManager/conf.d
cat > /etc/NetworkManager/conf.d/90-aouateos-bridge.conf <<EOF
# Managed by AouateOS: these are run by systemd-networkd, libvirt and podman.
[keyfile]
unmanaged-devices=interface-name:br0;interface-name:$nic;interface-name:virbr*;interface-name:vnet*;interface-name:veth*;interface-name:podman*
EOF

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
