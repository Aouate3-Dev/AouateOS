#!/bin/bash
# Watch every drive (SATA, SAS and NVMe): early-warning counters, a short self-test every Sunday
# at 03:00 and a long one every three months, and a message to your phone when a drive has a problem
# (the smartd hook in /etc/smartmontools/run.d). Temperature is watched by the web panel instead, with
# limits that suit hard drives and SSDs separately, so smartd's own temperature check is off.
# Drives that are asleep are left asleep (-n standby).
# Only the stock /etc/smartd.conf is replaced; a hand-edited one is left alone.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh

conf=${AOUATEOS_SMARTD_CONF:-/etc/smartd.conf}
if [ -f "$conf" ] && grep -q '^# AouateOS' "$conf"; then log "smartd already set up"; exit 0; fi
if [ -f "$conf" ] && grep -vE '^[[:space:]]*(#|$)' "$conf" | grep -vq '^DEVICESCAN'; then
    log "smartd.conf has your own entries; leaving it alone"
    exit 0
fi
if [ -f "$conf" ]; then cp -a "$conf" "$conf.dist"; fi
cat > "$conf" <<'CONF'
# AouateOS: monitor every drive; see /usr/lib/aouateos/firstboot.d/56-smartd.sh
# Short self-test Sundays 03:00; long self-test on the 1st of Jan/Apr/Jul/Oct at 04:00.
DEVICESCAN -d removable -a -n standby,q -W 0,0,0 -s (S/../../7/03|L/(01|04|07|10)/01/./04) -m root -M exec /usr/share/smartmontools/smartd-runner
CONF
chmod 0644 "$conf"
systemctl restart smartmontools.service >/dev/null 2>&1 || systemctl restart smartd.service >/dev/null 2>&1 || true
log "smartd watches every drive"
