#!/usr/bin/env bash
# Boots the ISO's LIVE session (the graphical installer) in QEMU and checks that
# the Calamares window comes up. Takes a screenshot too.
#
#   tests/qemu-live.sh [path/to.iso]
# Needs: qemu-system-x86, ovmf, xorriso, python3 (KVM recommended). Output: build/live-gui/
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
ISO=${1:-$(ls -1t "$ROOT"/build/*.iso 2>/dev/null | head -n1 || true)}
[ -f "$ISO" ] || { echo "no ISO found; run: make iso" >&2; exit 1; }
OUT="$ROOT/build/live-gui"; rm -rf "$OUT"; mkdir -p "$OUT"
log() { printf '[live %s] %s\n' "$(date +%T)" "$*"; }
tailserial() { tr -d '\r' < "$OUT/serial.log" | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tail -n "${1:-60}" | cut -c1-220; }
die() { log "FAIL: $*"; log "---- serial console (last 80 lines) ----"; tailserial 80; exit 1; }

CODE=/usr/share/OVMF/OVMF_CODE_4M.fd; VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -f "$CODE" ] || { CODE=/usr/share/OVMF/OVMF_CODE.fd; VARS=/usr/share/OVMF/OVMF_VARS.fd; }
[ -f "$CODE" ] || die "OVMF not installed"
cp "$VARS" "$OUT/vars.fd"
ACCEL=(-accel tcg); [ -w /dev/kvm ] && ACCEL=(-accel kvm -cpu host)

# Live kernel and initrd from the ISO (the squashfs stays on the ISO).
listing=$(xorriso -indev "$ISO" -ls /live 2>/dev/null || true)
K=$(echo "$listing" | grep -o "vmlinuz[^' ]*" | head -n1); R=$(echo "$listing" | grep -o "initrd[^' ]*" | head -n1)
[ -n "$K" ] && [ -n "$R" ] || die "no live kernel/initrd in /live of the ISO"
xorriso -osirrox on -indev "$ISO" -extract "/live/$K" "$OUT/vmlinuz" -extract "/live/$R" "$OUT/initrd" >/dev/null 2>&1 \
    || die "could not extract the live kernel"

: > "$OUT/serial.log"
qemu-system-x86_64 -machine q35 "${ACCEL[@]}" -smp 2 -m 4096 \
    -drive "if=pflash,format=raw,readonly=on,file=$CODE" -drive "if=pflash,format=raw,file=$OUT/vars.fd" \
    -drive "file=$ISO,media=cdrom,readonly=on" \
    -kernel "$OUT/vmlinuz" -initrd "$OUT/initrd" \
    -append "boot=live components hostname=aouateos aouateos.osk console=ttyS0,115200n8 systemd.journald.forward_to_console=1 systemd.show_status=0" \
    -nic user,model=virtio-net-pci -vga std -display none \
    -serial "file:$OUT/serial.log" -monitor "unix:$OUT/mon.sock,server,nowait" &
QEMU=$!
trap 'kill "$QEMU" 2>/dev/null || true' EXIT

# Keys go to the VM through the QEMU monitor.
sendkeys() {
    python3 - "$OUT/mon.sock" "$@" <<'PY'
import socket, sys, time
s = socket.socket(socket.AF_UNIX); s.connect(sys.argv[1]); time.sleep(0.5); s.recv(4096)
for k in sys.argv[2:]:
    s.sendall(("sendkey %s\n" % k).encode()); time.sleep(0.25)
time.sleep(0.5); s.close()
PY
}

log "booting the live session (serial log: $OUT/serial.log)"
deadline=$((SECONDS + ${LIVE_TIMEOUT:-900}))
typed=0
while [ "$SECONDS" -lt "$deadline" ]; do
    kill -0 "$QEMU" 2>/dev/null || die "QEMU exited early"
    # The installer first asks for an optional branding code: type "potato" (the BrenduhNet look).
    if [ "$typed" = 0 ] && grep -q 'AOUATEOS-LIVE: brand code prompt' "$OUT/serial.log"; then
        log "the branding code prompt is up; typing the code"
        sleep 8
        sendkeys p o t a t o ret
        typed=1
    fi
    if grep -q 'AOUATEOS-LIVE: calamares is running' "$OUT/serial.log"; then break; fi
    if grep -q 'AOUATEOS-LIVE: calamares exited' "$OUT/serial.log"; then die "Calamares stopped right after starting"; fi
    if grep -qE 'aouateos-live-gui.service: (Failed|Main process exited)' "$OUT/serial.log"; then die "the graphical session failed"; fi
    sleep 5
done
grep -q 'AOUATEOS-LIVE: calamares is running' "$OUT/serial.log" || die "no Calamares after ${LIVE_TIMEOUT:-900}s"
[ "$typed" = 1 ] || die "the branding code prompt never appeared"
grep -q 'AOUATEOS-LIVE: brand code accepted: brenduhnet' "$OUT/serial.log" || die "the code potato was not accepted"
grep -q 'AOUATEOS-LIVE: brand brenduhnet' "$OUT/serial.log" || die "the installer did not switch to the BrenduhNet branding"
grep -q 'AOUATEOS-LIVE: on-screen keyboard started' "$OUT/serial.log" || die "the on-screen keyboard did not start (aouateos.osk)"
log "Calamares is running with the BrenduhNet branding; taking a screenshot"
sleep 5

python3 - "$OUT" <<'PY' || die "could not take a screenshot"
import socket, sys, time, os
out = sys.argv[1]
s = socket.socket(socket.AF_UNIX); s.connect(out + "/mon.sock"); time.sleep(0.5); s.recv(4096)
s.sendall(("screendump %s/screen.ppm\n" % out).encode()); time.sleep(3); s.close()
PY
python3 - "$OUT" <<'PY' || die "the screen looks empty, or it does not have the BrenduhNet colours"
import sys, zlib, struct
out = sys.argv[1]
data = open(out + "/screen.ppm", "rb").read()
parts = data.split(b"\n", 3)
w, h = map(int, parts[1].split()); px = parts[3]
colors = set()
for i in range(0, len(px) - 2, 3 * 997):
    colors.add(px[i:i + 3])
def png(path, w, h, rgb):
    raw = b"".join(b"\0" + rgb[y * w * 3:(y + 1) * w * 3] for y in range(h))
    def ch(t, d): c = struct.pack(">I", len(d)) + t + d; return c + struct.pack(">I", zlib.crc32(t + d) & 0xffffffff)
    open(path, "wb").write(b"\x89PNG\r\n\x1a\n" + ch(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 2, 0, 0, 0)) + ch(b"IDAT", zlib.compress(raw, 1)) + ch(b"IEND", b""))
png(out + "/screen.png", w, h, px)
print("screen %dx%d, %d distinct sampled colours" % (w, h, len(colors)))
# BrenduhNet's installer is amber on near-black: the highlighted sidebar entry and logo are amber.
amber = sum(1 for i in range(0, len(px) - 2, 3) if px[i] > 190 and 90 < px[i + 1] < 175 and px[i + 2] < 60)
print("amber pixels: %d" % amber)
sys.exit(0 if len(colors) > 12 and amber > 300 else 1)
PY
log "OK: the graphical installer starts (screenshot: $OUT/screen.png)"
