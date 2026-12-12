#!/bin/bash
# Install the software bundles chosen in the installer (aouateos-tools).
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices
[ -n "${TOOLKITS// }" ] || { log "no toolkits selected (see: aouateos-tools list)"; exit 0; }
# shellcheck disable=SC2086
aouateos-tools install $TOOLKITS
