#!/bin/bash
# Desktop installs: hand the LAN bridge (br0) to NetworkManager, so the
# network tray applet and the web panel both show and change the real
# connection. Headless servers keep systemd-networkd.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

if [ "$DESKTOP" = none ]; then
    log "no desktop: staying on systemd-networkd"
    exit 0
fi
if [ -e "$AOUATEOS_STATE/network-fallback" ] || [ ! -d /sys/class/net/br0 ]; then
    log "no br0 bridge: leaving the network as the installer set it up"
    exit 0
fi
if ! /usr/sbin/aouateos-net use networkmanager; then
    # It already went back to systemd-networkd on its own. Don't bounce the
    # network on every boot; leave a marker for aouateos-check instead.
    log "NetworkManager handover failed; staying on systemd-networkd (retry: sudo aouateos-net use networkmanager)"
    touch "$AOUATEOS_STATE/netmanager-failed"
fi
