#!/bin/bash
# NVIDIA proprietary driver (Debian's packaged LTS driver, DKMS), plus the
# 32-bit libraries Steam needs and the NVENC/NVDEC libraries Plex uses for
# hardware transcoding.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

has_extra nvidia || { log "NVIDIA driver not selected"; exit 0; }
has_nvidia_gpu || { log "NVIDIA selected but no NVIDIA GPU found; skipping"; exit 0; }

# Under Secure Boot the DKMS module can't load unless it is signed with an
# enrolled key, which needs a person at the console. Skip and say so.
if mokutil --sb-state 2>/dev/null | grep -qi enabled; then
    log "Secure Boot is on, so the NVIDIA driver was not installed (it would not load)."
    log "Turn Secure Boot off in the firmware settings, then run: sudo rm /var/lib/aouateos/firstboot/65-nvidia.done && sudo aouateos-firstboot"
    exit 0
fi

dpkg --add-architecture i386
wait_online
retry 3 apt-get update -q
apt_install "linux-headers-$(uname -r)" linux-headers-amd64
apt_install nvidia-kernel-dkms nvidia-driver firmware-misc-nonfree \
    libnvidia-encode1 libnvcuvid1 nvidia-driver-libs:i386 nvidia-vulkan-icd:i386
# Plex needs the GPU device nodes; it is already in the video/render groups.
request_reboot
log "NVIDIA driver installed; reboot pending"
