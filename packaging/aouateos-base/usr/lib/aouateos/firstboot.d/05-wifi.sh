#!/bin/bash
# Join the Wi-Fi network chosen in the installer, before any step that needs
# the network. A Wi-Fi card needs its firmware loaded first, so the
# installer only saves the name and password (/etc/aouateos/wifi-setup); the
# real interface name is known now. Needs no NetworkManager: step 10 moves
# the login there once the network is up.
set -euo pipefail
# shellcheck source=../lib.sh
. /usr/lib/aouateos/lib.sh

HINT=/etc/issue.d/aouateos-network.issue
have_route() { [ -n "$(ip -o -4 route show default 2>/dev/null)" ]; }
wifi_present() {
    local d
    for d in /sys/class/net/*; do
        if [ -d "$d/wireless" ] || [ -d "$d/phy80211" ]; then return 0; fi
    done
    return 1
}
hint() {
    mkdir -p /etc/issue.d
    printf 'No network. To join Wi-Fi: sudo aouateos-wifi console\n' > "$HINT"
}

if [ -s /etc/aouateos/wifi-setup ]; then
    if /usr/sbin/aouateos-wifi bootstrap; then
        rm -f "$HINT"
        exit 0
    fi
    hint
    log "couldn't join the Wi-Fi network from the installer; run: sudo aouateos-wifi console"
    exit 1
fi

# Nothing saved: if there's Wi-Fi but no network, say how to fix it on the login screen.
for _ in $(seq 1 10); do have_route && break; sleep 2; done
if have_route; then
    rm -f "$HINT"
elif wifi_present; then
    hint
    log "no network; the login screen now says how to join Wi-Fi"
fi
exit 0
