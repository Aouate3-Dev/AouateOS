#!/bin/bash
# Remove GRUB's "Loading Linux ..." / "Loading initial ramdisk ..." messages from grub.cfg, so the
# themed menu goes straight to the boot splash instead of a text box. Safe to run any time; run it
# again after a manual `update-grub` (kernel installs do it automatically).
set -u
cfg=${AOUATEOS_GRUB_CFG:-/boot/grub/grub.cfg}
[ -f "$cfg" ] || exit 0
grep -Eq "^[[:space:]]*echo[[:space:]]+'(Loading Linux|Loading initial ramdisk)" "$cfg" || exit 0
tmp=$(mktemp "$cfg.XXXXXX") || exit 0
grep -Ev "^[[:space:]]*echo[[:space:]]+'(Loading Linux|Loading initial ramdisk)" "$cfg" >"$tmp"
# Never leave a broken boot menu: keep the old file unless the new one passes GRUB's own check.
if command -v grub-script-check >/dev/null 2>&1 && ! grub-script-check "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"; exit 0
fi
chmod --reference="$cfg" "$tmp" 2>/dev/null
mv "$tmp" "$cfg"
