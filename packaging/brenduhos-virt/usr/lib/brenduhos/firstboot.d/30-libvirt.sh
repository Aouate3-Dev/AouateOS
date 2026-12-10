#!/bin/bash
# libvirt networks: the built-in NAT network ("default") plus a bridged
# network on br0 ("host-bridge") so VMs can live on the LAN.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/brenduhos/lib.sh

virsh() { command virsh -q -c qemu:///system "$@"; }

systemctl start libvirtd.service

if virsh net-info default >/dev/null 2>&1; then
    virsh net-autostart default
    virsh net-start default 2>/dev/null || true
fi

if [ -d /sys/class/net/br0 ]; then
    if ! virsh net-info host-bridge >/dev/null 2>&1; then
        virsh net-define /usr/share/brenduhos/libvirt/host-bridge.xml
    fi
    virsh net-autostart host-bridge
    virsh net-start host-bridge 2>/dev/null || true
else
    log "no br0; skipping host-bridge network (NAT network still available)"
fi

if [ ! -e /dev/kvm ]; then
    log "WARNING: /dev/kvm missing; enable VT-x/AMD-V in the BIOS for fast VMs"
fi
