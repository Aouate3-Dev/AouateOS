#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-branding/usr/lib/aouateos/early-kms.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "  PASS  $1"; }; no() { echo "  FAIL  $1"; fail=1; }
mkdir -p "$T/drm/card0/device" "$T/drv/i915" "$T/etc"
ln -s "$T/drv/i915" "$T/drm/card0/device/driver"
export AOUATEOS_DRM_DIR=$T/drm AOUATEOS_INITRAMFS_MODULES=$T/etc/modules AOUATEOS_NO_INITRAMFS=1
"$S" >/dev/null; grep -qx i915 "$T/etc/modules" && ok "Intel driver added" || no "i915 not added"
"$S" >/dev/null; [ "$(grep -c '^i915' "$T/etc/modules")" = 1 ] && ok "second run adds nothing" || no "duplicate line"
rm -f "$T/drm/card0/device/driver"; mkdir -p "$T/drv/virtio_gpu"; ln -s "$T/drv/virtio_gpu" "$T/drm/card0/device/driver"; : > "$T/etc/modules"
"$S" >/dev/null; [ ! -s "$T/etc/modules" ] && ok "other drivers left alone" || no "touched a VM driver"
grep -q 'systemd.show_status=false' "$ROOT/packaging/aouateos-branding/etc/default/grub.d/90-aouateos.cfg" && ok "boot text hidden on the command line" || no "cmdline"
exit $fail
