#!/bin/bash
# Put your unattended-install settings onto an AouateOS ISO.
#
#   scripts/make-unattended-iso.sh aouateos.iso aouateos-install.conf aouateos-auto.iso
#
# The result is the same ISO plus your aouateos-install.conf. With AUTOINSTALL=yes, the
# boot menu starts the unattended install by itself after 5 seconds; with AUTOINSTALL=no it
# still offers it as a menu entry. Needs xorriso (sudo apt install xorriso).
#
# Alternative with no tool at all: write the ISO to a USB stick, then copy
# aouateos-install.conf into the stick's top folder and choose "unattended install" in the
# boot menu. (Automatic start needs this script.)
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
[ $# -eq 3 ] || { sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
in=$1 conf=$2 out=$3
[ -f "$in" ] || { echo "no such ISO: $in" >&2; exit 1; }
[ -f "$conf" ] || { echo "no such file: $conf" >&2; exit 1; }
[ "$in" != "$out" ] || { echo "the output must be a different file than the input" >&2; exit 1; }
command -v xorriso >/dev/null || { echo "xorriso is needed: sudo apt install xorriso" >&2; exit 1; }

# Check the settings now, so mistakes show up here and not at the installer.
export AOUATEOS_TEMPLATES=$here/iso/config/includes.installer/aouateos.templates
if ! sh "$here/iso/config/includes.installer/aouateos-autoconf.sh" --check "$conf" ; then
    echo "The settings in $conf are not usable (see above); not building." >&2
    exit 1
fi
if grep -Eiq '^[[:space:]]*AUTOINSTALL[[:space:]]*=[[:space:]]*(yes|true|on|1)' "$conf"; then auto=1; else auto=0; fi

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
install -m 600 "$conf" "$tmp/aouateos-install.conf"
args=(-indev "$in" -outdev "$out" -boot_image any replay -map "$tmp/aouateos-install.conf" /aouateos-install.conf)
if [ "$auto" = 1 ]; then
    echo 'set aouateos_auto=1' > "$tmp/aouateos-auto.cfg"
    args+=(-map "$tmp/aouateos-auto.cfg" /boot/grub/aouateos-auto.cfg)
fi
xorriso "${args[@]}" -commit
echo
if [ "$auto" = 1 ]; then
    echo "Done: $out starts the install by itself 5 seconds after boot, ERASING the disk named in the settings."
else
    echo "Done: $out has your settings; choose \"unattended install\" in its boot menu."
fi
echo "The settings (including any password) are readable by anyone with this ISO or USB stick."
