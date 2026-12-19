#!/bin/bash
# aouateos-lte, aouateos-rfid, aouateos-autorotate against stub tools.
set -u
cd "$(dirname "$0")/.." || exit 1
D=packaging/aouateos-desktop/usr/bin
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }

# --- LTE: stub mmcli and nmcli
cat > "$T/mmcli" <<'EOS'
#!/bin/bash
case "$*" in
  "-L -K") echo "modem-list.length : 1"; echo "modem-list.value[1] : /org/freedesktop/ModemManager1/Modem/0" ;;
  "-m /org/freedesktop/ModemManager1/Modem/0 -K")
    echo "modem.generic.manufacturer : Sierra"; echo "modem.generic.model : EM7455"
    echo "modem.generic.state : connected"; echo "modem.generic.signal-quality.value : 71"
    echo "modem.3gpp.operator-name : Test Mobile"; echo "modem.generic.access-technologies.value[1] : lte"
    echo "modem.generic.sim : /org/freedesktop/ModemManager1/SIM/0" ;;
esac
EOS
cat > "$T/nmcli" <<EOS
#!/bin/bash
echo "\$*" >> "$T/nm.log"
EOS
chmod +x "$T/mmcli" "$T/nmcli"
out=$(AOUATEOS_MMCLI="$T/mmcli" AOUATEOS_NMCLI="$T/nmcli" bash $D/aouateos-lte status)
case "$out" in *"Sierra EM7455"*"connected"*"71%"*"Test Mobile (lte)"*"SIM:        found"*) ok "lte status" ;; *) no "lte status: $out" ;; esac
AOUATEOS_MMCLI="$T/mmcli" AOUATEOS_NMCLI="$T/nmcli" bash $D/aouateos-lte apn fast.t-mobile.com >/dev/null
grep -q "connection add type gsm ifname \* con-name aouateos-lte gsm.apn fast.t-mobile.com connection.autoconnect yes" "$T/nm.log" && ok "apn saved" || no "apn: $(cat "$T/nm.log")"
AOUATEOS_MMCLI="$T/mmcli" AOUATEOS_NMCLI="$T/nmcli" bash $D/aouateos-lte apn 'bad apn;rm' >/dev/null 2>&1 && no "bad apn accepted" || ok "bad apn refused"
out=$(AOUATEOS_MMCLI="$T/nomm" bash $D/aouateos-lte status 2>&1)
case "$out" in *"aouateos-tools install tablet"*) ok "missing ModemManager explained" ;; *) no "missing mm: $out" ;; esac

# --- RFID: stub scriptor and pcsc_scan
printf '#!/bin/bash\ncat >/dev/null\necho "< 04 A2 3B 1C 90 00"\n' > "$T/scriptor"
printf '#!/bin/bash\necho "0: Test Reader 00 00"\n' > "$T/pcsc_scan"
printf '#!/bin/bash\ncat >/dev/null\necho "Reading..."\n' > "$T/scriptor-none"
chmod +x "$T"/scriptor "$T"/pcsc_scan "$T"/scriptor-none
out=$(AOUATEOS_SCRIPTOR="$T/scriptor" bash $D/aouateos-rfid uid)
[ "$out" = "UID: 04A23B1C" ] && ok "rfid uid" || no "rfid uid: $out"
AOUATEOS_SCRIPTOR="$T/scriptor-none" bash $D/aouateos-rfid uid >/dev/null 2>&1 && no "no card should fail" || ok "no card reported"
out=$(AOUATEOS_PCSC_SCAN="$T/pcsc_scan" bash $D/aouateos-rfid list)
case "$out" in *"Test Reader"*) ok "rfid list" ;; *) no "rfid list: $out" ;; esac

# --- rotation maps
[ "$(bash $D/aouateos-autorotate --map right-up)" = "right 0 1 0 -1 0 1 0 0 1" ] && ok "map right-up" || no "map right-up"
[ "$(bash $D/aouateos-autorotate --map bottom-up)" = "inverted -1 0 1 0 -1 1 0 0 1" ] && ok "map bottom-up" || no "map bottom-up"
bash $D/aouateos-autorotate --map sideways >/dev/null 2>&1 && no "bad orientation accepted" || ok "bad orientation refused"
XDG_CONFIG_HOME="$T/cfg" bash $D/aouateos-autorotate lock >/dev/null; [ -e "$T/cfg/aouateos/autorotate-off" ] && ok "lock file" || no "lock file"
XDG_CONFIG_HOME="$T/cfg" bash $D/aouateos-autorotate unlock >/dev/null; [ ! -e "$T/cfg/aouateos/autorotate-off" ] && ok "unlock" || no "unlock"
exit $fail
