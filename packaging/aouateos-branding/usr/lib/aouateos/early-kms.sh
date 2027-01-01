#!/bin/bash
# Load the screen driver inside the initramfs, so the boot animation is drawn once on the real
# display and the picture doesn't jump, flicker or show text when the driver loads later.
# Only Intel (i915) and AMD (amdgpu) screens; anything else is left alone. Safe to run any time.
set -u
DRM=${AOUATEOS_DRM_DIR:-/sys/class/drm}
MODS=${AOUATEOS_INITRAMFS_MODULES:-/etc/initramfs-tools/modules}
changed=0
for c in "$DRM"/card[0-9]*; do
    [ -e "$c/device/driver" ] || continue
    d=$(basename "$(readlink -f "$c/device/driver")")
    case $d in i915|amdgpu) ;; *) continue ;; esac
    [ -f "$MODS" ] || { [ -d "$(dirname "$MODS")" ] || exit 0; : > "$MODS"; }
    if ! grep -Eq "^[[:space:]]*$d([[:space:]]|$)" "$MODS"; then
        printf '%s\n' "$d" >> "$MODS"
        echo "early-kms: $d added to the initramfs"
        changed=1
    fi
done
if [ "$changed" = 1 ] && [ -z "${AOUATEOS_NO_INITRAMFS:-}" ] && command -v update-initramfs >/dev/null 2>&1; then
    update-initramfs -u >/dev/null 2>&1 || true
fi
exit 0
