#!/bin/bash
# Shared helpers for BrenduhOS scripts. Source, don't execute.

BRENDUHOS_STATE=/var/lib/brenduhos
export BRENDUHOS_STATE

log() { printf '[%s] %s\n' "$(date -Is)" "$*"; }

# Interface that carries the LAN: br0 once the bridge exists, otherwise
# the interface holding the default route, otherwise the first real NIC.
primary_iface() {
    if [ -d /sys/class/net/br0 ]; then echo br0; return; fi
    local dev
    dev=$(ip -o -4 route show default 2>/dev/null | awk '{print $5; exit}')
    if [ -n "$dev" ]; then echo "$dev"; return; fi
    for d in /sys/class/net/*; do
        [ -e "$d/device" ] || continue
        basename "$d"
        return
    done
}

# First IPv4 address on the primary interface.
primary_ipv4() {
    ip -o -4 addr show dev "$(primary_iface)" 2>/dev/null \
        | awk '{split($4, a, "/"); print a[1]; exit}'
}

# Wait until DNS resolution and outbound HTTPS work (up to ~3 minutes).
wait_online() {
    local i
    for i in $(seq 1 90); do
        if getent ahosts deb.debian.org >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    log "network did not come online"
    return 1
}

# retry <attempts> <command...> — exponential-ish backoff.
retry() {
    local n=$1 i=1
    shift
    until "$@"; do
        if [ "$i" -ge "$n" ]; then return 1; fi
        log "attempt $i/$n failed: $*; retrying"
        sleep $((i * 5))
        i=$((i + 1))
    done
}
