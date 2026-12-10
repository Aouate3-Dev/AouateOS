#!/bin/bash
# Phone alerts via ntfy if chosen in the installer.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices
[ "$NOTIFY" = true ] || { log "alerts not enabled (sudo aouateos-notify --setup)"; exit 0; }
[ -s /etc/aouateos/notify.conf ] || aouateos-notify --setup
