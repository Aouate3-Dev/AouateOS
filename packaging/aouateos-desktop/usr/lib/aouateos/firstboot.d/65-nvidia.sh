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

dpkg --add-architecture i386
wait_online
retry 3 apt-get update -q
apt_install "linux-headers-$(uname -r)" linux-headers-amd64
apt_install nvidia-kernel-dkms nvidia-driver firmware-misc-nonfree \
    libnvidia-encode1 libnvcuvid1 nvidia-driver-libs:i386 nvidia-vulkan-icd:i386

if mokutil --sb-state 2>/dev/null | grep -qi enabled; then
    log "WARNING: Secure Boot is on. The DKMS module must be signed with an"
    log "enrolled MOK key or the driver will not load (see wiki.debian.org/SecureBoot)."
fi
# Plex needs the GPU device nodes; it is already in the video/render groups.
request_reboot
log "NVIDIA driver installed; reboot pending"
