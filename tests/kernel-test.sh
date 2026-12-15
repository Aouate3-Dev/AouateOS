#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
K=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-kernel
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
U=1111-2222
cat > "$T/grub.cfg" <<EOF
submenu 'Advanced options for AouateOS' \$menuentry_id_option 'gnulinux-advanced-$U' {
	menuentry 'AouateOS, with Linux 6.12.121+deb13-rt-amd64' --class gnu \$menuentry_id_option 'gnulinux-6.12.121+deb13-rt-amd64-advanced-$U' {
	}
	menuentry 'AouateOS, with Linux 6.12.121+deb13-amd64' --class gnu \$menuentry_id_option 'gnulinux-6.12.121+deb13-amd64-advanced-$U' {
	}
	menuentry 'AouateOS, with Linux 6.17.4-x64v3-xanmod1' --class gnu \$menuentry_id_option 'gnulinux-6.17.4-x64v3-xanmod1-advanced-$U' {
	}
	menuentry 'AouateOS, with Linux 6.12.74+deb13-amd64' --class gnu \$menuentry_id_option 'gnulinux-6.12.74+deb13-amd64-advanced-$U' {
	}
	menuentry 'AouateOS, with Linux 6.12.121+deb13-amd64 (recovery mode)' \$menuentry_id_option 'gnulinux-6.12.121+deb13-amd64-recovery-$U' {
	}
}
EOF
export AOUATEOS_GRUB_CFG=$T/grub.cfg AOUATEOS_GRUB_D=$T/grub.d AOUATEOS_KERNEL_CHOICE=$T/choice AOUATEOS_KERNEL_NOUPDATE=1
export OUT=$T/grub.d/91-aouateos-kernel.cfg
chk "status runs" '[ -n "$("$K" status | grep "^running=")" ]'
chk "bad flavour refused" '! "$K" set bogus 2>/dev/null'
if [ "$(id -u)" = 0 ]; then
    "$K" set standard >/dev/null
    chk "standard picks the newest standard kernel" 'grep -q "gnulinux-advanced-$U>gnulinux-6.12.121+deb13-amd64-advanced-$U" "$OUT"'
    chk "standard never picks rt or recovery" '! grep -q "rt-amd64\|recovery" "$OUT"'
    "$K" set rt >/dev/null
    chk "rt picks the rt kernel" 'grep -q "gnulinux-advanced-$U>gnulinux-6.12.121+deb13-rt-amd64-advanced-$U" "$OUT"'
    chk "choice remembered" '[ "$(cat "$T/choice")" = rt ] && [ -n "$("$K" status | grep "^chosen=rt")" ]'
    AOUATEOS_SECUREBOOT=off AOUATEOS_CPU_LEVEL=3 "$K" set xanmod >/dev/null
    chk "xanmod picks the xanmod kernel" 'grep -q "gnulinux-advanced-$U>gnulinux-6.17.4-x64v3-xanmod1-advanced-$U" "$OUT"'
    chk "xanmod package follows the CPU level" '[ "$(AOUATEOS_CPU_LEVEL=3 "$K" status | grep "^xanmod_package=")" = xanmod_package=linux-xanmod-x64v3 ]'
    chk "standard still skips xanmod" '"$K" set standard >/dev/null; ! grep -q xanmod "$OUT"'
    chk "secure boot blocks xanmod" '! AOUATEOS_SECUREBOOT=on "$K" set xanmod 2>/dev/null'
    "$K" set auto >/dev/null
    chk "auto removes the override" '[ ! -e "$OUT" ]'
fi
exit $fail
