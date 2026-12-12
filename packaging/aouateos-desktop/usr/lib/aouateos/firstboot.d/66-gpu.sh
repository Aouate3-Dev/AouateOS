#!/bin/bash
# Hardware video encoding for AMD and Intel GPUs (VA-API) so Steam Remote Play
# and Sunshine do not fall back to the CPU. NVIDIA is handled by 65-nvidia.sh.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

[ "$DESKTOP" != none ] || exit 0
has_extra steam || has_extra sunshine || { log "no streaming selected; skipping GPU encoders"; exit 0; }
vendors=$(gpu_vendors)
[ -n "$vendors" ] || { log "no GPU found; skipping"; exit 0; }

wait_online
apt_install_available mesa-va-drivers mesa-vulkan-drivers vainfo vulkan-tools libva-utils
case "$vendors" in
    *0x8086*) apt_install_available intel-media-va-driver i965-va-driver intel-gpu-tools ;;
esac
case "$vendors" in
    *0x1002*) apt_install_available firmware-amd-graphics radeontop ;;
esac
add_user_groups render video input
for u in plex; do id "$u" >/dev/null 2>&1 && usermod -aG render,video "$u" || true; done
log "GPU encoders ready (check with: vainfo)"
