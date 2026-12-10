#!/usr/bin/env bash
# Boot the ISO in a QEMU/KVM test VM: UEFI, a 32 GB OS disk and two 20 GB
# "data" disks. Disks persist in build/vm/ so you can reboot into the
# installed system with:  scripts/run-vm.sh --no-cdrom
#
# Host ports forwarded to the VM (user-mode networking):
#   localhost:2222  -> SSH         localhost:32400 -> Plex
#   localhost:8443  -> Pi-hole UI  localhost:8445  -> panel (phase 2)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
VM="$ROOT/build/vm"
mkdir -p "$VM"

iso=$(ls -1t "$ROOT"/build/*.iso 2>/dev/null | head -n1 || true)
cdrom=()
if [ "${1:-}" != "--no-cdrom" ]; then
    [ -n "$iso" ] || { echo "No ISO in build/. Run: make iso" >&2; exit 1; }
    cdrom=(-drive "file=$iso,media=cdrom,readonly=on" -boot order=dc)
fi

for d in os:32G data1:20G data2:20G; do
    name=${d%%:*}; size=${d##*:}
    [ -f "$VM/$name.qcow2" ] || qemu-img create -q -f qcow2 "$VM/$name.qcow2" "$size"
done

# UEFI firmware (OVMF) with a per-VM writable vars file.
code=/usr/share/OVMF/OVMF_CODE_4M.fd
vars=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -f "$code" ] || { code=/usr/share/OVMF/OVMF_CODE.fd; vars=/usr/share/OVMF/OVMF_VARS.fd; }
fw=()
if [ -f "$code" ]; then
    [ -f "$VM/vars.fd" ] || cp "$vars" "$VM/vars.fd"
    fw=(-drive "if=pflash,format=raw,readonly=on,file=$code"
        -drive "if=pflash,format=raw,file=$VM/vars.fd")
else
    echo "OVMF not found (apt install ovmf); booting with legacy BIOS" >&2
fi

accel=(-accel tcg)
[ -w /dev/kvm ] && accel=(-accel kvm -cpu host)

exec qemu-system-x86_64 \
    -machine q35 "${accel[@]}" -smp 4 -m 6144 \
    "${fw[@]}" \
    -drive "file=$VM/os.qcow2,if=virtio,format=qcow2" \
    -drive "file=$VM/data1.qcow2,if=virtio,format=qcow2" \
    -drive "file=$VM/data2.qcow2,if=virtio,format=qcow2" \
    "${cdrom[@]}" \
    -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:2222-:22,hostfwd=tcp:127.0.0.1:32400-:32400,hostfwd=tcp:127.0.0.1:8443-:8443,hostfwd=tcp:127.0.0.1:8445-:443,hostfwd=tcp:127.0.0.1:3389-:3389" \
    -vga virtio -display "${DISPLAY_MODE:-gtk}"
