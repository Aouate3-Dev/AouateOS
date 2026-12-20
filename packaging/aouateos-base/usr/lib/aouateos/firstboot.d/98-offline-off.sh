#!/bin/bash
# Offline install: after the first pass over the setup steps, go back to the normal package
# sources and delete the local copy of the packages. A step that needed the internet (and so
# failed) is retried on the next boot, now with the normal sources.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh

[ -e /etc/aouateos/offline ] || exit 0
/usr/sbin/aouateos-offline off
if [ -s "$AOUATEOS_STATE/offline/not-bundled.txt" ]; then
    log "these were not on the install medium and need internet; connect, then reboot or run: sudo aouateos-setup"
    sed 's/^/    /' "$AOUATEOS_STATE/offline/not-bundled.txt"
fi
