#!/bin/sh
# Runs when lightdm.service fails. If the PIN login screen was switched on, switch it off again and
# restart LightDM, so a broken login screen can never leave a machine without one.
CONF=${AOUATEOS_LIGHTDM_CONF:-/etc/lightdm/lightdm.conf.d/45-aouateos-greeter.conf}
MARK=${AOUATEOS_GREETER_RESCUED:-/var/lib/aouateos/greeter-rescued}
[ -e "$CONF" ] || exit 0
rm -f "$CONF"
mkdir -p "$(dirname "$MARK")"
date -u +%FT%TZ > "$MARK"
logger -t aouateos-greeter "LightDM failed with the PIN login screen on; switched back to the standard login screen" 2>/dev/null || true
[ -n "${AOUATEOS_NO_SYSTEMCTL:-}" ] && exit 0
systemctl reset-failed lightdm.service >/dev/null 2>&1 || true
systemctl --no-block restart lightdm.service >/dev/null 2>&1 || true
exit 0
