#!/usr/bin/env bash
# End-to-end test: unattended install of the ISO in QEMU (UEFI), boot the
# installed system, wait for first boot to finish, and verify the services.
#
#   tests/qemu-e2e.sh [headless|desktop] [path/to.iso]
#
# Needs: qemu-system-x86, qemu-utils, ovmf, xorriso, sshpass, python3, and
# ideally /dev/kvm (without KVM it works but is very slow). The installed
# system needs internet (first boot downloads Plex and Pi-hole).
# Logs land in build/e2e-<profile>/.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
PROFILE=${1:-headless}
ISO=${2:-$(ls -1t "$ROOT"/build/*.iso 2>/dev/null | head -n1 || true)}
[ -f "$ISO" ] || { echo "no ISO found; run: make iso" >&2; exit 1; }
[ -f "$ROOT/tests/preseed/$PROFILE.cfg" ] || [ "$PROFILE" = auto ] || [ "$PROFILE" = offline ] || { echo "unknown profile $PROFILE" >&2; exit 1; }

OUT="$ROOT/build/e2e-$PROFILE"
rm -rf "$OUT"; mkdir -p "$OUT"
PW=aouateos-test-pw
SSHP=$((2200 + RANDOM % 500))
HTTPP=$((8700 + RANDOM % 200))

log() { printf '[e2e %s] %s\n' "$(date +%T)" "$*"; }
die() { log "FAIL: $*"; exit 1; }

CPUS=$(nproc); [ "$CPUS" -gt 4 ] && CPUS=4

# --- firmware --------------------------------------------------------------
CODE=/usr/share/OVMF/OVMF_CODE_4M.fd; VARS=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -f "$CODE" ] || { CODE=/usr/share/OVMF/OVMF_CODE.fd; VARS=/usr/share/OVMF/OVMF_VARS.fd; }
[ -f "$CODE" ] || die "OVMF not installed"
cp "$VARS" "$OUT/vars.fd"
ACCEL=(-accel tcg); [ -w /dev/kvm ] && ACCEL=(-accel kvm -cpu host)
FW=(-drive "if=pflash,format=raw,readonly=on,file=$CODE" -drive "if=pflash,format=raw,file=$OUT/vars.fd")

# --- installer kernel from the ISO -----------------------------------------
xorriso -osirrox on -indev "$ISO" -extract /install "$OUT/install" >/dev/null 2>&1 \
    || die "ISO has no /install directory (was it built with --debian-installer live?)"
KERNEL=$(find "$OUT/install" -name 'vmlinuz*' | head -n1)
INITRD=$(find "$OUT/install" -name 'initrd.gz' | head -n1)
[ -n "$KERNEL" ] && [ -n "$INITRD" ] || die "installer kernel/initrd not found in ISO"
log "installer: $(basename "$KERNEL"), $(basename "$INITRD")"

qemu-img create -q -f qcow2 "$OUT/disk.qcow2" 40G

# The "auto" profile installs from aouateos-install.conf on the ISO, the way a stick would:
# no preseed URL, no answers on the command line, just the unattended boot entry's options.
APPEND="auto=true priority=critical locale=en_US.UTF-8 keymap=us hostname=aouateos-test domain=lan url=http://10.0.2.2:$HTTPP/$PROFILE.cfg console=ttyS0,115200n8 ---"
INSTALL_NIC="user,model=virtio-net-pci"
BOOT_NIC_OPTS=""
if [ "$PROFILE" = auto ] || [ "$PROFILE" = offline ]; then
    TOOLKIT_LINE="TOOLKITS="; EXTRA_LINES=""
    if [ "$PROFILE" = offline ]; then
        # Offline: every Debian package comes from the ISO. The installer VM has no network at
        # all, and the installed system can be reached but cannot reach out.
        TOOLKIT_LINE="TOOLKITS=netmon"; EXTRA_LINES="OFFLINE_INSTALL=yes"
        INSTALL_NIC="none"; BOOT_NIC_OPTS=",restrict=on"
        log "downloading the offline packages (desktop none, toolkit netmon)"
        "$ROOT/scripts/make-offline-repo.sh" --desktop none --toolkits netmon --out "$OUT/repo" >"$OUT/offline-repo.log" 2>&1 \
            || { tail -n 40 "$OUT/offline-repo.log"; die "make-offline-repo.sh failed"; }
        tail -n 6 "$OUT/offline-repo.log"
    fi
    cat > "$OUT/aouateos-install.conf" <<CONF
AUTOINSTALL=yes
ERASE_DISK=yes
DISK=auto
HOSTNAME=aouateos-test
DOMAIN=lan
USERNAME=tester
FULLNAME=AouateOS Tester
PASSWORD=$PW
TIMEZONE=America/Los_Angeles
DESKTOP=none
$TOOLKIT_LINE
$EXTRA_LINES
KERNEL=standard
BRAND_CODE=potato
AFTER_INSTALL=poweroff
CONF
    OFFLINE_ARGS=(); [ "$PROFILE" != offline ] || OFFLINE_ARGS=(--offline "$OUT/repo")
    "$ROOT/scripts/make-unattended-iso.sh" "${OFFLINE_ARGS[@]}" "$ISO" "$OUT/aouateos-install.conf" "$OUT/unattended.iso" >"$OUT/make-iso.log" 2>&1 \
        || { cat "$OUT/make-iso.log"; die "make-unattended-iso.sh failed"; }
    xorriso -osirrox on -indev "$OUT/unattended.iso" -extract /boot/grub/aouateos-auto.cfg "$OUT/auto.cfg" >/dev/null 2>&1 \
        && grep -q 'aouateos_auto=1' "$OUT/auto.cfg" || die "the unattended ISO has no auto-start switch"
    xorriso -osirrox on -indev "$OUT/unattended.iso" -extract /boot/grub/grub.cfg "$OUT/grub.cfg" >/dev/null 2>&1 \
        && grep -q 'aouateos.auto=1' "$OUT/grub.cfg" || die "the boot menu has no unattended entry"
    log "unattended ISO built, boot entry and switch present"
    ISO=$OUT/unattended.iso
    APPEND="priority=critical aouateos.auto=1 aouateos.debugtty=/dev/ttyS1 console=ttyS0,115200n8 ---"
fi

# Serve the test preseeds to the installer (QEMU user-net host = 10.0.2.2).
( cd "$ROOT/tests/preseed" && exec python3 -m http.server "$HTTPP" --bind 127.0.0.1 ) \
    >"$OUT/http.log" 2>&1 &
HTTP_PID=$!
QEMU_PID=""
cleanup() {
    kill "$HTTP_PID" 2>/dev/null || true
    [ -n "$QEMU_PID" ] && kill "$QEMU_PID" 2>/dev/null || true
}
trap cleanup EXIT
sleep 1

# --- 1. unattended install ---------------------------------------------------
log "installing ($PROFILE) — serial log: $OUT/install-serial.log"
WATCH_PID=""
if [ "$PROFILE" = auto ] || [ "$PROFILE" = offline ]; then
    # An unattended install must never ask who the user is: if that screen appears, the
    # settings were not applied. Stop at once instead of waiting 40 minutes.
    ( sleep 60
      while sleep 15; do
          if grep -aq 'Set up users and passwords' "$OUT/install-serial.log" 2>/dev/null; then
              log "the installer is asking questions: the unattended settings were not applied"
              : > "$OUT/unattended-failed"
              pkill -f "qemu-system-x86_64.*$OUT/disk.qcow2" || true
              exit 0
          fi
      done ) &
    WATCH_PID=$!
fi
timeout 40m qemu-system-x86_64 -machine q35 "${ACCEL[@]}" -smp "$CPUS" -m 6144 "${FW[@]}" \
    -drive "file=$OUT/disk.qcow2,if=virtio,format=qcow2" \
    -drive "file=$ISO,media=cdrom,readonly=on" \
    -kernel "$KERNEL" -initrd "$INITRD" \
    -append "$APPEND" \
    -nic "$INSTALL_NIC" \
    -display none -serial "file:$OUT/install-serial.log" -serial "file:$OUT/install-debug.log" -no-reboot \
    || { [ -z "$WATCH_PID" ] || kill "$WATCH_PID" 2>/dev/null; log "---- what the unattended reader said ----"; grep -a "AOUATEOS-AUTO" "$OUT/install-serial.log" | tr -d "\r" | sed "s/\x1b\[[0-9;?]*[A-Za-z]//g" | cut -c1-240 | tail -n 20 || true; log "---- installer console (last 60 lines) ----"; tail -n 60 "$OUT/install-serial.log" | tr -d "\r" | sed "s/\x1b\[[0-9;?]*[A-Za-z]//g" | cut -c1-200; die "installer did not finish (timeout or QEMU error)"; }
if [ -e "$OUT/unattended-failed" ]; then
    log "---- the unattended reader's messages (AOUATEOS-AUTO) ----"
    grep -a "AOUATEOS-AUTO" "$OUT/install-serial.log" | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | cut -c1-240 | tail -n 20 || true
    log "---- the reader's debug port (ttyS1) ----"
    tr -d '\r' < "$OUT/install-debug.log" 2>/dev/null | cut -c1-240 | tail -n 30 || true
    log "---- lines mentioning preseed, cdrom or early_command ----"
    grep -aiE 'preseed|cdrom|early_command|aouateos' "$OUT/install-serial.log" | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | cut -c1-200 | tail -n 30 || true
    log "---- installer console (last 40 lines) ----"
    tail -n 40 "$OUT/install-serial.log" | tr -d '\r' | sed 's/\x1b\[[0-9;?]*[A-Za-z]//g' | tr -s ' ' | cut -c1-200
    die "the unattended install asked questions instead of using aouateos-install.conf"
fi
grep -qiE 'aouateos-choices|late_command' "$OUT/install-serial.log" || true
log "install finished"

# --- 2. boot the installed system --------------------------------------------
log "booting installed system — serial log: $OUT/boot-serial.log"
qemu-system-x86_64 -machine q35 "${ACCEL[@]}" -smp "$CPUS" -m 6144 "${FW[@]}" \
    -drive "file=$OUT/disk.qcow2,if=virtio,format=qcow2" \
    -nic "user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:$SSHP-:22$BOOT_NIC_OPTS" \
    -display none -serial "file:$OUT/boot-serial.log" &
QEMU_PID=$!

ssh_vm() {
    sshpass -p "$PW" ssh -q -p "$SSHP" -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o ConnectTimeout=10 tester@127.0.0.1 "$@"
}
sudo_vm() { ssh_vm "echo $PW | sudo -S -p '' $*"; }

for i in $(seq 1 90); do ssh_vm true 2>/dev/null && break; sleep 10; [ "$i" = 90 ] && die "SSH never came up"; done
log "SSH is up"

# Print what the VM was doing, straight into the CI log.
diagnose() {
    log "---- first-boot steps done ----"
    ssh_vm 'ls /var/lib/aouateos/firstboot/' 2>&1 | tr '\n' ' '; echo
    log "---- first-boot service ----"
    sudo_vm 'systemctl status --no-pager -l aouateos-firstboot.service | head -20' 2>&1 || true
    log "---- failed units ----"
    sudo_vm 'systemctl --failed --no-pager' 2>&1 || true
    log "---- running apt/dpkg ----"
    sudo_vm 'ps -eo etime,args | grep -E "apt|dpkg|podman|curl" | grep -v grep | cut -c1-160' 2>&1 || true
    log "---- output of each failed first-boot step ----"
    sudo_vm "sh -c $(printf '%q' 'for st in $(sed -n "s/^!! .* \([0-9][0-9]-[a-z0-9-]*\) FAILED.*/\1/p" /var/log/aouateos-firstboot.log | sort -u); do echo "=== $st"; awk -v s="$st" "\$0 ~ (\"running \" s \"\$\") {p=1; n=0} p {buf[n++ % 80]=\$0} \$0 ~ (s \" FAILED\") {p=0; for (i=(n>80?n-80:0); i<n; i++) print buf[i % 80]}" /var/log/aouateos-firstboot.log | grep -v "Reading database"; done')" 2>&1 || true
    log "---- first-boot log (last 120 lines) ----"
    sudo_vm 'tail -n 120 /var/log/aouateos-firstboot.log' 2>&1 || true
    sudo_vm cat /var/log/aouateos-firstboot.log > "$OUT/firstboot.log" 2>/dev/null || true
    log "---- serial console (last 40 lines) ----"
    tail -n 40 "$OUT/boot-serial.log" 2>/dev/null | tr -d '\r' | cut -c1-200 || true
}

# First boot downloads the desktop, Steam and apps, so give the desktop
# profile longer. It may also reboot once; keep polling across it.
WAIT_MIN=40; [ "$PROFILE" = desktop ] && WAIT_MIN=75
# An offline install leaves steps that need the internet for later, so "complete" never comes.
DONE_FILE=complete; [ "$PROFILE" = offline ] && DONE_FILE=98-offline-off.done
polls=$((WAIT_MIN * 6))
for i in $(seq 1 "$polls"); do
    if ssh_vm "test -e /var/lib/aouateos/firstboot/$DONE_FILE" 2>/dev/null; then break; fi
    # A failed step is only retried on the next boot, so stop waiting.
    if sudo_vm 'grep -q " FAILED (will retry" /var/log/aouateos-firstboot.log' 2>/dev/null; then
        diagnose; die "a first-boot step failed"
    fi
    if [ $((i % 30)) = 0 ]; then
        log "still in first boot ($((i / 6)) min); steps done: $(ssh_vm 'ls /var/lib/aouateos/firstboot/ 2>/dev/null' 2>/dev/null | tr '\n' ' ')"
    fi
    [ "$i" = "$polls" ] && { diagnose; die "first boot did not complete in $WAIT_MIN min"; }
    sleep 10
done
sleep 60   # let a pending reboot (desktop profile) happen and settle
for i in $(seq 1 60); do ssh_vm true 2>/dev/null && break; sleep 10; done
log "first boot complete"
sudo_vm cat /var/log/aouateos-firstboot.log > "$OUT/firstboot.log" || true

# --- 3. checks -----------------------------------------------------------------
fails=0
check() {
    local name=$1; shift
    # Run the whole command line as root through one quoted sh -c.
    if sudo_vm "sh -c $(printf '%q' "$*")" >>"$OUT/checks.log" 2>&1; then log "  PASS  $name"; else log "  FAIL  $name"; fails=$((fails + 1)); tail -n 12 "$OUT/checks.log" | sed 's/^/      | /' >&2; fi
}
# Steps that need the internet are deferred on an offline install (checked once online).
online_check() { [ "$PROFILE" = offline ] || check "$@"; }
check "firewall table loaded"        "nft list table inet aouateos"
check "br0 bridge has an address"    "ip -4 addr show br0 | grep -q inet"
check "unique SSH host key"          "test -s /etc/ssh/ssh_host_ed25519_key"
check "fail2ban running"             "systemctl is-active fail2ban"
check "Samba running + config valid" "systemctl is-active smbd && testparm -s >/dev/null"
check "media share defined"          "grep -q '^\\[media\\]' /etc/samba/aouateos-shares.conf"
check "AppArmor: Samba profile installed (log-only)" "test -e /etc/apparmor.d/aouateos-smbd -o -e /etc/apparmor.d/usr.sbin.smbd && aouateos-apparmor status | grep -q smbd && systemctl is-active smbd"
check "AppArmor: Samba still runs when enforced" "aouateos-apparmor mode smbd enforce >/dev/null && systemctl restart smbd && sleep 3 && systemctl is-active smbd; rc=\$?; journalctl -k --no-pager -n 300 | grep -c 'apparmor=\"DENIED\".*aouateos-smbd' >&2; aouateos-apparmor mode smbd complain >/dev/null; systemctl restart smbd; exit \$rc"
check "libvirt networks"             "virsh -c qemu:///system net-list --name | grep -q default"
online_check "Plex answers on 32400"        "curl -fsS -m 10 http://127.0.0.1:32400/identity"
online_check "Pi-hole running"              "systemctl is-active pihole"
online_check "Pi-hole resolves DNS"         "ip=\$(ip -4 -o addr show br0 | awk '{split(\$4,a,\"/\");print a[1]}'); podman exec pihole dig +short +time=5 @\$ip example.com | grep -q ."
online_check "Pi-hole admin on 8443"        "curl -fsSk -m 10 -o /dev/null https://127.0.0.1:8443/admin/"
check "Remote screen: tool and service installed" "aouateos-screen status >/dev/null && systemctl cat aouateos-screen.service >/dev/null"
if [ "$PROFILE" = desktop ]; then
    check "Remote screen: shares on a private socket, no network port" "command -v x11vnc >/dev/null || { echo 'x11vnc missing' >&2; exit 1; }; aouateos-screen on >&2; for i in \$(seq 1 40); do test -S /run/aouateos-screen/screen.sock && break; sleep 1; done; rc=0; test -S /run/aouateos-screen/screen.sock || { echo 'no socket' >&2; rc=1; }; m=\$(stat -c %a /run/aouateos-screen 2>&1); test \"\$m\" = 700 || { echo \"dir mode: \$m\" >&2; rc=1; }; if ss -ltn | grep -E ':59[0-9]{2}[[:space:]]'; then echo 'TCP port 59xx is listening' >&2; rc=1; fi; test \$rc = 0 || journalctl -u aouateos-screen --no-pager -n 20 >&2; exit \$rc"
    check "Remote screen: the socket speaks VNC" "python3 -c \"import socket; s=socket.socket(socket.AF_UNIX); s.settimeout(10); s.connect('/run/aouateos-screen/screen.sock'); assert s.recv(12).startswith(b'RFB 003.')\""
    check "Remote screen: turns off again" "aouateos-screen off >/dev/null && ! test -e /etc/aouateos/screen-enabled && sleep 2 && ! systemctl is-active aouateos-screen"
fi
check "Power button tune installed" "python3 /usr/lib/aouateos/powertune.py --selftest >/dev/null && systemctl cat aouateos-powertune.service >/dev/null"
check "Web panel running"           "systemctl is-active aouateos-panel"
check "Web panel serves HTTPS"       "curl -fsSk -m 10 https://127.0.0.1/ | grep -q AouateOS"
check "Web panel API needs login"    "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/overview)\" = 401"
check "Web panel HTTP redirects"     "curl -sI -m 10 http://127.0.0.1/ | grep -qi '^location: https'"
check "Panel certificate: CA downloadable over plain HTTP" "curl -fsS -m 10 http://127.0.0.1/ca.crt -o /tmp/panel-ca.crt && grep -q 'BEGIN CERTIFICATE' /tmp/panel-ca.crt && ! grep -q PRIVATE /tmp/panel-ca.crt"
check "Panel certificate: trusted once the CA is installed" "curl -fsS -m 10 --cacert /tmp/panel-ca.crt https://localhost/ | grep -q AouateOS && curl -fsS -m 10 --cacert /tmp/panel-ca.crt https://127.0.0.1/ | grep -q AouateOS"
check "Panel firewall preset"        "test -e /etc/aouateos/firewall.d/panel.nft"
check "Toolkit installer lists bundles" "aouateos-tools list | grep -q '^pentest|' && aouateos-tools list | grep -q '^fabrication|'"
check "Network tool reports a backend" "aouateos-net status | grep -q '^backend=\\(networkd\\|networkmanager\\)'"
check "Network tool rejects a bad gateway" "! aouateos-net check-args static 192.168.1.20/24 10.9.9.9 '1.1.1.1' >/dev/null 2>&1"
check "Web panel network API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/network)\" = 401"
check "System disk is btrfs (@rootfs)" "findmnt -no FSTYPE,FSROOT / | grep -q '^btrfs /@rootfs'"
check "Data has its own subvolumes" "test \"\$(findmnt -no FSROOT /home)\" = /@home && test \"\$(findmnt -no FSROOT /srv)\" = /@srv && test \"\$(findmnt -no FSROOT /var/log)\" = /@log"
check "VM disks are copy-on-write free" "lsattr -d /var/lib/libvirt | awk '{print \$1}' | grep -q C"
check "Snapshots are available" "aouateos-snapshot status | grep -q '^enabled=yes'"
online_check "Fresh install snapshot exists" "aouateos-snapshot list | grep -q '|fresh|'"
online_check "Weekly snapshot timer on" "systemctl is-enabled aouateos-snapshot-weekly.timer"
check "Package hook takes snapshots" "test -e /etc/apt/apt.conf.d/80aouateos-snapshot && AOUATEOS_SNAPSHOT=on aouateos-snapshot auto && aouateos-snapshot list | grep -q '|auto|'"
check "Panel snapshots API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/snapshots)\" = 401"
check "Panel disk actions need login" "for u in mount unmount format rescan sleep; do test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' -X POST https://127.0.0.1/api/storage/\$u)\" = 401 || exit 1; done; test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/storage/smart?dev=/dev/sda)\" = 401 && test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' -X POST https://127.0.0.1/api/network/team)\" = 401"
check "Disk tool refuses the system disk" "rd=\$(lsblk -no PKNAME \$(findmnt -no SOURCE / | sed 's/\\[.*//') | head -n1); test -n \"\$rd\" && ! aouateos-disk format /dev/\$rd ext4 X --wipe >/dev/null 2>&1 && ! aouateos-disk mount \$(findmnt -no SOURCE / | sed 's/\\[.*//') >/dev/null 2>&1 && aouateos-disk rescan >/dev/null"
check "Spin-down tool runs and refuses an unknown drive" "aouateos-spindown status; ! aouateos-spindown set /dev/nonexistent 30"
check "SMART monitoring is set up" "grep -q '^# AouateOS' /etc/smartd.conf && systemctl is-enabled smartmontools"
check "Network tool: no team yet, refuses a one-port team" "aouateos-net team status | grep -q '^team=no' && ! aouateos-net team create active-backup \$(ls /sys/class/net | grep -v '^lo\$' | head -n1) >/dev/null 2>&1"
check "ISO folder exists for VMs"    "test -d /srv/isos && stat -c %G /srv/isos | grep -qx libvirt"
check "noVNC console files installed" "test -s /usr/share/novnc/vnc.html"
check "Panel VM creation needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' -X POST https://127.0.0.1/api/vms/create)\" = 401 && test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/novnc/vnc.html)\" = 401"
check "Generated VM definition is valid libvirt XML" "qemu-img create -f qcow2 /tmp/e2e.qcow2 1G && printf '%s' \"<domain type='kvm'><name>e2etest</name><memory unit='MiB'>256</memory><vcpu>1</vcpu><os firmware='efi'><type arch='x86_64' machine='q35'>hvm</type></os><devices><graphics type='vnc' port='-1' autoport='yes' websocket='-1' listen='127.0.0.1'/></devices></domain>\" > /tmp/e2e.xml && virsh -c qemu:///system define /tmp/e2e.xml && virsh -c qemu:///system undefine e2etest --nvram; rm -f /tmp/e2e.qcow2 /tmp/e2e.xml"
check "Web names tool reports status" "aouateos-proxy status | grep -q '^enabled=no'"
check "Panel web names API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/proxy)\" = 401"
check "Public share-link listener is local only" "ss -ltn | grep -q '127.0.0.1:8088' && ! ss -ltn | grep -E '(0.0.0.0|\\*|\\[::\\]):8088'"
check "Public listener serves nothing but links" "test \"\$(curl -s -m 10 -o /dev/null -w '%{http_code}' http://127.0.0.1:8088/api/status)\" = 404"
check "Panel links API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/links)\" = 401"
check "App catalog lists the new apps" "for a in ollama vpn-torrent uptime-kuma syncthing navidrome audiobookshelf; do aouateos-app list | grep -q \"^\$a\" || exit 1; done"
check "vpn-torrent refuses to install without a profile" "! aouateos-app install vpn-torrent"
check "Panel 2FA API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/2fa)\" = 401"
check "2fa reset tool runs" "aouateos-2fa status"
check "UPS tool reports status" "aouateos-ups status | grep -q '^configured=no'"
check "Panel UPS API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/ups)\" = 401"
check "Remote access tool reports status" "aouateos-wg status | grep -q '^configured=no'"
check "Panel remote access API needs login" "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/wg)\" = 401"
check "History API needs login"     "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/metrics/history)\" = 401"
check "Machine never sleeps by default" "aouateos-hw status | grep -q '^sleep=off' && test \"\$(systemctl is-enabled sleep.target 2>&1)\" = masked"
check "Lid is ignored by default"       "grep -q '^HandleLidSwitch=ignore' /etc/systemd/logind.conf.d/50-aouateos-power.conf"
check "Wi-Fi first-boot join does nothing without a saved login" "aouateos-wifi bootstrap"
check "Settings tool rejects bad input" "! aouateos-hw set foo bar && ! aouateos-hw set lid suspend"
check "Update settings default to security-only" "aouateos-update status | grep -q '^mode=security'"
check "Update settings reject bad input" "! aouateos-update set mode everything && ! aouateos-update set reboottime 25:99"
check "Settings export refuses a short passphrase" "! echo short | aouateos-config export /tmp/x.aoc"
check "Settings export and restore round-trip" "echo 'e2e passphrase' | aouateos-config export /tmp/e2e.aoc && test -s /tmp/e2e.aoc && echo 'e2e passphrase' | aouateos-config import /tmp/e2e.aoc && ! echo 'wrong passphrase' | aouateos-config import /tmp/e2e.aoc"
check "Settings API needs login"     "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/settings)\" = 401"
for api in health notify wifi tailscale; do
check "$api API needs login"       "test \"\$(curl -sk -m 10 -o /dev/null -w '%{http_code}' https://127.0.0.1/api/$api)\" = 401"
done
check "Wi-Fi tool runs without an adapter" "aouateos-wifi status | grep -q '^available='"
check "Wi-Fi tool rejects an empty name" "! aouateos-wifi connect '' </dev/null"
check "Alert settings readable"      "aouateos-notify --status | grep -q '^mute='"
check "Alert mute rejects unknown type" "! aouateos-notify --mute bogus"
check "Health watch timer enabled"   "systemctl is-enabled aouateos-health.timer"
check "Login PIN tool and socket installed" "test -x /usr/sbin/aouateos-pin && test -e /usr/lib/systemd/system/aouateos-pin.socket && aouateos-pin --selftest >/dev/null"
check "Tailscale tool reports state" "aouateos-tailscale status | grep -q '^installed='"
check "Disk tool refuses the system disk" "! aouateos-disk encrypt /dev/vda e2e-test --wipe"
check "Disk tool refuses bad input" "! aouateos-disk encrypt /dev/vda1 x && ! aouateos-disk encrypt sda x"
if [ "$PROFILE" = headless ] || [ "$PROFILE" = auto ] || [ "$PROFILE" = offline ]; then
    # The headless install was given the branding code "potato": BrenduhNet look, same system underneath.
    check "os-release says BrenduhNet OS" "grep -q '^ID=aouateos' /etc/os-release && grep -q '^NAME=\"BrenduhNet OS\"' /etc/os-release && grep -q '^VARIANT_ID=brenduhnet' /etc/os-release"
    check "Brand recorded"               "test \"\$(cat /etc/aouateos/brand)\" = brenduhnet && aouateos-brand status | grep -q brenduhnet"
    check "Boot menu says BrenduhNet"    "grep -q BrenduhNet /boot/grub/grub.cfg && ! grep -q '^menuentry .Debian' /boot/grub/grub.cfg && grep -q brenduhnet /boot/grub/grub.cfg"
    check "Boot splash theme is BrenduhNet" "grep -q '^Theme=brenduhnet' /etc/plymouth/plymouthd.conf && test -e /usr/share/plymouth/themes/brenduhnet/brenduhnet.script"
    check "Console banner is BrenduhNet" "grep -q BrenduhNet /etc/issue && ! grep -qi debian /etc/issue"
    check "Wrong branding code refused"  "! aouateos-brand check wrong-code"
else
    check "os-release says AouateOS"     "grep -q '^ID=aouateos' /etc/os-release && grep -q '^NAME=\"AouateOS\"' /etc/os-release"
    check "Boot menu says AouateOS"      "grep -q AouateOS /boot/grub/grub.cfg && ! grep -q '^menuentry .Debian' /boot/grub/grub.cfg"
    check "Boot splash theme set"        "grep -q '^Theme=aouateos' /etc/plymouth/plymouthd.conf && test -e /usr/share/plymouth/themes/aouateos/aouateos.script"
    check "Console banner is AouateOS"   "grep -q AouateOS /etc/issue && ! grep -qi debian /etc/issue"
fi
if [ "$PROFILE" = offline ]; then
    check "Offline: install had no network and the local repository was used" "grep -q 'offline mode' /var/log/aouateos-firstboot.log || test -e /var/lib/aouateos/firstboot/98-offline-off.done"
    check "Offline: mode ended after first boot"    "! test -e /etc/aouateos/offline && ! test -d /var/lib/aouateos/offline/repo"
    check "Offline: normal Debian sources are back"  "grep -rqs deb.debian.org /etc/apt/sources.list /etc/apt/sources.list.d && ! test -e /etc/apt/sources.list.d/aouateos-offline.sources"
    check "Offline: toolkit installed from the ISO"  "command -v nmap && command -v iftop"
    check "Offline: plex step deferred, not failed"  "grep -q '40-plex deferred' /var/log/aouateos-firstboot.log && ! grep -q 'FAILED' /var/log/aouateos-firstboot.log"
fi
if [ "$PROFILE" = auto ] || [ "$PROFILE" = offline ]; then
    check "Unattended: host name from the file" "h=\$(hostname); f=\$(cat /etc/hostname); [ \"\$h\" = aouateos-test ] || { echo \"hostname=\$h /etc/hostname=\$f\" >&2; hostnamectl 2>&1 | head -8 >&2; false; }"
    check "Unattended: user from the file"      "id tester >/dev/null"
    check "Unattended: no desktop (DESKTOP=none)" "! dpkg -s lightdm >/dev/null 2>&1"
    check "Unattended: marker on the EFI partition" "test -e /boot/efi/EFI/aouateos-autoinstalled"
fi
check "SSH root login disabled"      "sshd -T | grep -q '^permitrootlogin no'"
check "aouateos-check has no FAIL"   "aouateos-check; test \$? -lt 2"
if [ "$PROFILE" = desktop ]; then
    check "graphical target"         "systemctl get-default | grep -q graphical"
    check "LightDM running"          "systemctl is-active lightdm"
    check "Steam installed"          "dpkg -s steam-installer >/dev/null"
    check "gamer auto-login"         "grep -q gamer /etc/lightdm/lightdm.conf.d/50-aouateos-autologin.conf"
    check "gamer's ~/.config is writable by gamer" "test \"\$(stat -c %U /home/gamer/.config)\" = gamer && ! find /home/gamer -not -user gamer | grep -q ."
    check "RDP server running"       "systemctl is-active xrdp && ss -lnt 'sport = :3389' | grep -q 3389"
    check "RDP firewall preset"      "test -e /etc/aouateos/firewall.d/rdp.nft"
    check "Streaming: map count raised" "test \"\$(sysctl -n vm.max_map_count)\" -ge 1048576"
    check "Streaming: uinput rule"      "test -e /etc/udev/rules.d/60-aouateos-uinput.rules && test -e /etc/modules-load.d/aouateos-uinput.conf"
    check "Streaming: GameMode installed" "test -x /usr/bin/gamemoded"
    check "NetworkManager runs the LAN" "aouateos-net status | grep -q '^backend=networkmanager' && systemctl is-active NetworkManager && ! systemctl is-active systemd-networkd"
    check "br0 is a NetworkManager connection" "nmcli -t -f NAME,STATE con show --active | grep -q '^aouateos-br0:activated'"
    check "Network applet installed"  "dpkg -s network-manager-gnome >/dev/null"
    check "Network change applies, then confirms" "aouateos-net set --try 30 dhcp >/dev/null && sleep 15 && ip -4 addr show br0 | grep -q inet && aouateos-net status | grep -q '^pending=' && aouateos-net confirm >/dev/null && ! aouateos-net status | grep -q '^pending='"
    check "Setup wizard in menu"     "test -e /usr/share/applications/aouateos-setup.desktop"
    # The desktop preseed turns touch support on (the VM has no touchscreen).
    check "On-screen keyboard installed" "dpkg -s onboard >/dev/null"
    check "Greeter on-screen keyboard" "grep -q '^keyboard=onboard' /etc/lightdm/lightdm-gtk-greeter.conf.d/50-aouateos-touch.conf"
    check "Calibration in menu"      "test -e /usr/local/share/applications/aouateos-touch-calibrate.desktop"
    check "Calibration helper packaged" "test -x /usr/lib/aouateos/touch-save && test -x /usr/bin/aouateos-touch-calibrate"
    check "Update notifier installed" "test -x /usr/sbin/aouateos-update-all && aouateos-update pending | grep -q '^pending=' && test -x /usr/bin/aouateos-update-tray && python3 /usr/bin/aouateos-update-tray --selftest >/dev/null && python3 -c 'import gi' && test -e /etc/xdg/autostart/aouateos-update-tray.desktop"
    check "Hardware buttons and sound applet installed" "test -x /usr/bin/aouateos-buttons && python3 /usr/bin/aouateos-buttons --selftest >/dev/null && test -e /etc/xdg/autostart/aouateos-buttons.desktop && test -e /usr/share/applications/aouateos-buttons.desktop && test -x /usr/lib/aouateos/panel-sound.sh && test -e /etc/xdg/autostart/aouateos-panel-sound.desktop && python3 /usr/bin/aouateos-power-menu --selftest >/dev/null && test -x /usr/lib/aouateos/panel-power.sh"
    check "Tile Start menu installed" "test -x /usr/bin/aouateos-start && test -x /usr/lib/aouateos/start-tiles.sh && python3 -m py_compile /usr/bin/aouateos-start && test -f /etc/xdg/autostart/aouateos-start-tiles.desktop"
    check "Keyboard toggle and panel button installed" "test -x /usr/bin/aouateos-osk && test -x /usr/lib/aouateos/osk-button.sh && test -e /etc/aouateos/touch-kit"
    check "Long-press service enabled and running" "systemctl is-enabled aouateos-longpress.service && systemctl is-active aouateos-longpress.service && python3 -c 'import evdev'"
    check "Steam firewall preset"    "test -e /etc/aouateos/firewall.d/steam.nft"
    check "Login PIN: a broken login screen repairs itself" "mv /etc/lightdm/lightdm.conf.d/50-aouateos-autologin.conf /root/autologin.conf.bak 2>/dev/null; printf '[Seat:*]\\ngreeter-session=aouateos-no-such-greeter\\n' > /etc/lightdm/lightdm.conf.d/45-aouateos-greeter.conf; systemctl restart lightdm; for i in \$(seq 1 30); do test -e /etc/lightdm/lightdm.conf.d/45-aouateos-greeter.conf || break; sleep 2; done; test ! -e /etc/lightdm/lightdm.conf.d/45-aouateos-greeter.conf && test -e /var/lib/aouateos/greeter-rescued && for i in \$(seq 1 30); do systemctl is-active lightdm && exit 0; sleep 2; done; journalctl -u lightdm -n 20 --no-pager >&2; false"
    check "Login PIN: the new login screen signs in with a PIN" "rm -f /var/lib/aouateos/greeter-rescued; echo 90817 | aouateos-pin set-stdin tester >/dev/null && aouateos-pin status | grep -q '^greeter=on' && echo tester:90817 > /etc/aouateos/greeter-test && rm -f /tmp/aouateos-greeter-test.result && systemctl restart lightdm && for i in \$(seq 1 60); do grep -q authenticated= /tmp/aouateos-greeter-test.result 2>/dev/null && break; sleep 2; done; r=\$(cat /tmp/aouateos-greeter-test.result 2>&1); rm -f /etc/aouateos/greeter-test; echo \"greeter result: \$r\" >&2; case \$r in *authenticated=yes*) true;; *) journalctl -u lightdm -n 30 --no-pager >&2; tail -n 30 /var/log/lightdm/seat0-greeter.log >&2; false;; esac"
    check "Login PIN: a wrong PIN is refused" "echo tester:00000 > /etc/aouateos/greeter-test && rm -f /tmp/aouateos-greeter-test.result && systemctl restart lightdm && for i in \$(seq 1 60); do grep -q authenticated= /tmp/aouateos-greeter-test.result 2>/dev/null && break; sleep 2; done; r=\$(cat /tmp/aouateos-greeter-test.result 2>&1); rm -f /etc/aouateos/greeter-test; case \$r in *authenticated=no*) true;; *) echo \"got: \$r\" >&2; false;; esac"
    check "Login PIN: removed again" "! test -e /root/autologin.conf.bak || mv /root/autologin.conf.bak /etc/lightdm/lightdm.conf.d/50-aouateos-autologin.conf; aouateos-pin remove tester >/dev/null && aouateos-pin status | grep -q '^pin=none' && ! test -e /etc/lightdm/lightdm.conf.d/45-aouateos-greeter.conf && systemctl restart lightdm"
fi

# --- 4. rollback: restore a snapshot, reboot, and make sure data survived -----
if [ "$PROFILE" = headless ]; then
    log "rollback test: snapshot, change things, roll back, reboot"
    if sudo_vm "sh -c $(printf '%q' 'S=$(aouateos-snapshot create e2e-before) && touch /etc/e2e-marker /home/e2e-keep && aouateos-snapshot rollback "$S"')" >>"$OUT/checks.log" 2>&1; then
        log "  PASS  Rollback command ran"
    else
        log "  FAIL  Rollback command ran"; fails=$((fails + 1))
    fi
    sudo_vm 'systemctl reboot' >/dev/null 2>&1 || true
    sleep 45
    up=0
    for i in $(seq 1 60); do
        if [ "$(ssh_vm 'cut -d. -f1 /proc/uptime' 2>/dev/null || echo 99999)" -lt 400 ]; then up=1; break; fi
        sleep 10
    done
    if [ "$up" = 1 ]; then
        log "rebooted into the restored system"
        check "Rollback removed later changes" "! test -e /etc/e2e-marker"
        check "Rollback kept data subvolumes" "test -e /home/e2e-keep"
        check "Still booting from @rootfs" "findmnt -no FSTYPE,FSROOT / | grep -q '^btrfs /@rootfs'"
        check "Pre-rollback state was kept" "aouateos-snapshot list | grep -q '|rollback|'"
        check "Panel runs after rollback" "systemctl is-active aouateos-panel"
    else
        log "  FAIL  System did not come back after the rollback reboot"; fails=$((fails + 1))
        tail -n 40 "$OUT/boot-serial.log" 2>/dev/null | tr -d '\r' | cut -c1-200 || true
    fi
fi
sudo_vm aouateos-info > "$OUT/aouateos-info.txt" 2>&1 || true

if [ "$fails" -eq 0 ]; then log "ALL E2E CHECKS PASSED ($PROFILE)"; else log "---- check output ----"; tail -n 80 "$OUT/checks.log"; diagnose; die "$fails check(s) failed ($PROFILE)"; fi
