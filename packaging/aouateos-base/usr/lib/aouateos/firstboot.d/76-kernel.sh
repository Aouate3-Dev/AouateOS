#!/bin/bash
# Install the XanMod kernel when it was chosen in the installer. It needs the
# network (the kernel comes from deb.xanmod.org), so it runs after the toolkits.
# aouateos-kernel itself refuses when Secure Boot is on (XanMod is unsigned);
# that is not a failure here, the system just stays on the Debian kernel.
set -uo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices
[ "${KERNEL:-standard}" = xanmod ] || { log "standard kernel (change it on the Kernel page or: sudo aouateos-kernel set)"; exit 0; }
defer_if_offline
if aouateos-kernel set xanmod; then
    log "XanMod kernel installed; it is used after the next reboot"
else
    log "XanMod was not installed (Secure Boot on, or no network). Retry later: sudo aouateos-kernel set xanmod"
fi
exit 0
