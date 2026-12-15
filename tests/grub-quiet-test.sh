#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-branding/usr/lib/aouateos/grub-quiet.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
cat > "$T/grub.cfg" <<'EOF'
menuentry 'AouateOS' {
	load_video
	echo	'Loading Linux 6.12.121+deb13-rt-amd64 ...'
	linux	/vmlinuz root=/dev/sda1 quiet splash
	echo	'Loading initial ramdisk ...'
	initrd	/initrd.img
}
echo 'keep this'
EOF
chmod 600 "$T/grub.cfg"
AOUATEOS_GRUB_CFG=$T/grub.cfg "$S"
chk "loading messages removed" '! grep -q "Loading" "$T/grub.cfg"'
chk "boot commands kept" 'grep -q "linux	/vmlinuz" "$T/grub.cfg" && grep -q "initrd	/initrd.img" "$T/grub.cfg" && grep -q "keep this" "$T/grub.cfg"'
chk "permissions kept" '[ "$(stat -c %a "$T/grub.cfg")" = 600 ]'
cp "$T/grub.cfg" "$T/copy"; AOUATEOS_GRUB_CFG=$T/grub.cfg "$S"
chk "second run changes nothing" 'cmp -s "$T/grub.cfg" "$T/copy"'
chk "missing file is fine" 'AOUATEOS_GRUB_CFG=$T/none "$S"'
exit $fail
