#!/bin/bash
# Once every other first-boot step is done, take the "Fresh install"
# snapshot and turn on the weekly one. Skipped when the disk isn't btrfs.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh

# Wait for the rest: a snapshot taken half-way would roll back to a
# half-finished system.
for step in /usr/lib/aouateos/firstboot.d/*.sh; do
    name=$(basename "$step" .sh)
    [ "$name" = 99-snapshot ] && continue
    [ -e "$AOUATEOS_STATE/firstboot/$name.done" ] || { log "waiting for $name before the first snapshot"; exit 75; }
done

status=$(/usr/sbin/aouateos-snapshot status)
if ! grep -q '^enabled=yes' <<<"$status"; then
    log "snapshots not available: $(sed -n 's/^reason=//p' <<<"$status")"
    exit 0
fi
systemctl enable --now aouateos-snapshot-weekly.timer
id=$(/usr/sbin/aouateos-snapshot create --kind fresh "Fresh install")
log "snapshot $id taken: Fresh install"
