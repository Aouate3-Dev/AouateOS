#!/bin/bash
# Catalog apps chosen in the installer.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices
for app in homeassistant jellyfin arr; do
    if has_extra "$app"; then defer_if_offline; break; fi
done
wait_online
for app in homeassistant jellyfin arr; do
    if has_extra "$app"; then aouateos-app install "$app"; fi
done
