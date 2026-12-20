#!/bin/bash
# Shared helpers for AouateOS scripts. Source, don't execute.

AOUATEOS_STATE=/var/lib/aouateos
export AOUATEOS_STATE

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

# A step that can only work with the internet (a vendor's repository, a download, a container
# image) calls this first. During an offline install it ends the step with status 75: "not
# now"; the runner does not count that as a failure and tries again on a later boot.
defer_if_offline() {
    [ -e /etc/aouateos/offline ] || return 0
    log "needs the internet: deferred until the offline install has finished and a network is up"
    exit 75
}

# Wait until DNS resolution and outbound HTTPS work (up to ~3 minutes).
wait_online() {
    local i
    # Offline install: packages come from the install medium, no network is needed.
    [ -e /etc/aouateos/offline ] && return 0
    for i in $(seq 1 90); do
        if getent ahosts deb.debian.org >/dev/null 2>&1; then return 0; fi
        sleep 2
    done
    log "network did not come online"
    return 1
}

# The keyring the system's deb.debian.org source is signed with. A second
# source for the same server must name the same file or apt refuses both.
debian_keyring() {
    local k f
    for f in /etc/apt/sources.list.d/*.sources; do
        [ -e "$f" ] || continue
        case "$f" in */aouateos-backports.sources) continue ;; esac
        k=$(grep -hs -A6 'deb\.debian\.org' "$f" | awk '/^Signed-By: *\// {print $2; exit}')
        [ -n "$k" ] && break
    done
    if [ -z "$k" ]; then
        k=/usr/share/keyrings/debian-archive-keyring.pgp
        [ -e "$k" ] || k=/usr/share/keyrings/debian-archive-keyring.gpg
    fi
    echo "$k"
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

# Install-time choices (written by the installer or aouateos-setup).
CHOICES=/etc/aouateos/install-choices.conf
# These are read by the scripts that source this file.
# shellcheck disable=SC2034
load_choices() {
    DESKTOP=xfce
    EXTRAS="steam desktop-apps rdp"
    GAMER_AUTOLOGIN=false
    NOTIFY=false
    TOOLKITS=""
    KERNEL=standard
    if [ -r "$CHOICES" ]; then
        # shellcheck source=/dev/null
        . "$CHOICES"
    fi
    # Without saved answers, default to the hardware that is present.
    if [ ! -r "$CHOICES" ]; then
        has_nvidia_gpu && EXTRAS="$EXTRAS nvidia"
        has_touchscreen && EXTRAS="$EXTRAS touch"
    fi
    return 0
}

# A touchscreen (or screen pen): an input device with INPUT_PROP_DIRECT and
# absolute axes.
has_touchscreen() {
    local d p a
    for d in /sys/class/input/input*; do
        p=$(cat "$d/properties" 2>/dev/null) || continue
        a=$(cat "$d/capabilities/abs" 2>/dev/null) || continue
        [ "$a" != 0 ] || continue
        [ $(( 0x${p##* } & 2 )) -ne 0 ] && return 0
    done
    return 1
}
has_tool() { case " ${TOOLKITS:-} " in *" $1 "*) return 0 ;; esac; return 1; }
has_extra() { case " ${EXTRAS:-} " in *" $1 "*) return 0 ;; esac; return 1; }

has_nvidia_gpu() {
    local d
    for d in /sys/bus/pci/devices/*; do
        [ "$(cat "$d/vendor" 2>/dev/null)" = "0x10de" ] || continue
        case "$(cat "$d/class" 2>/dev/null)" in 0x03*) return 0 ;; esac
    done
    return 1
}

# Ask the first-boot runner to reboot once everything has finished.
request_reboot() { touch "$AOUATEOS_STATE/firstboot/reboot-needed" 2>/dev/null || true; }

# Install packages. Finishes any interrupted dpkg run first, and refreshes
# the package lists when they are missing or more than 6 hours old (the ISO
# ships without lists, and the wizard may run weeks after install).
apt_install() {
    export DEBIAN_FRONTEND=noninteractive
    dpkg --configure -a >/dev/null 2>&1 || true
    if [ -z "$(find /var/lib/apt/lists -maxdepth 1 -name '*_Packages*' -mmin -360 2>/dev/null | head -n1)" ]; then
        retry 3 apt-get update -q
    fi
    retry 3 apt-get install -y -q -o Dpkg::Options::=--force-confold "$@"
}

# Refresh the package lists when missing or older than 6 hours.
apt_refresh() {
    if [ -z "$(find /var/lib/apt/lists -maxdepth 1 -name '*_Packages*' -mmin -360 2>/dev/null | head -n1)" ]; then
        retry 3 apt-get update -q
    fi
}

# Install whichever of the named packages exist in this release; skip (and
# log) the rest, and fall back to one-by-one if the batch fails, so one bad
# package never loses a whole toolkit.
apt_install_available() {
    local p ok=() skip=()
    apt_refresh
    for p in "$@"; do
        if apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/ && $2 != "(none)" {f=1} END {exit !f}'; then
            ok+=("$p")
        else
            skip+=("$p")
        fi
    done
    [ ${#skip[@]} -eq 0 ] || log "not available in this release, skipped: ${skip[*]}"
    [ ${#ok[@]} -gt 0 ] || return 0
    if ! apt_install "${ok[@]}"; then
        log "batch install failed; trying packages one at a time"
        for p in "${ok[@]}"; do apt_install "$p" || log "could not install $p"; done
    fi
    return 0
}

# The first human account (the one created by the installer), if any.
first_admin_user() { getent passwd 1000 | cut -d: -f1; }

# Add the first admin and the gamer account to groups that exist.
add_user_groups() {
    local u g
    for u in "$(first_admin_user)" gamer; do
        [ -n "$u" ] && id "$u" >/dev/null 2>&1 || continue
        for g in "$@"; do getent group "$g" >/dev/null && usermod -aG "$g" "$u"; done
    done
    return 0
}

# GPU vendor ids present (class 0x03xx): 10de NVIDIA, 1002 AMD, 8086 Intel.
gpu_vendors() {
    local d
    for d in /sys/bus/pci/devices/*; do
        case "$(cat "$d/class" 2>/dev/null)" in 0x03*) cat "$d/vendor" ;; esac
    done | sort -u
}
