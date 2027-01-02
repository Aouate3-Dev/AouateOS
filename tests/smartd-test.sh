#!/bin/bash
# The first-boot smartd step: writes a monitoring config over the stock one only.
set -u
cd "$(dirname "$0")/.." || exit 1
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
fails=0; ok() { echo "  PASS  $1"; }; no() { echo "  FAIL  $1"; fails=$((fails + 1)); }
mkdir -p "$T/bin" "$T/lib"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"; chmod +x "$T/bin/systemctl"
sed "s#^AOUATEOS_STATE=.*#AOUATEOS_STATE=$T/st#" packaging/aouateos-base/usr/lib/aouateos/lib.sh > "$T/lib/lib.sh"
sed "s#/usr/lib/aouateos/lib.sh#$T/lib/lib.sh#" packaging/aouateos-base/usr/lib/aouateos/firstboot.d/56-smartd.sh > "$T/step"; chmod +x "$T/step"
export PATH="$T/bin:$PATH" AOUATEOS_SMARTD_CONF="$T/smartd.conf"
run() { "$T/step" >"$T/out" 2>&1; }

printf '# stock\nDEVICESCAN -d removable -n standby -m root -M exec /usr/share/smartmontools/smartd-runner\n' > "$T/smartd.conf"
run && grep -q '^# AouateOS' "$T/smartd.conf" && grep -q '^DEVICESCAN .*-a .*-n standby,q' "$T/smartd.conf" && ok "replaces the stock file" || no "stock: $(cat "$T/out")"
grep -q -- '-s (S/../../7/03|L/(01|04|07|10)/01/./04)' "$T/smartd.conf" && ok "weekly short, quarterly long self-test" || no "schedule"
grep -q -- '-W 0,0,0' "$T/smartd.conf" && ok "temperature left to the panel" || no "temperature"
[ -f "$T/smartd.conf.dist" ] && grep -q '^# stock' "$T/smartd.conf.dist" && ok "stock file kept as .dist" || no ".dist"
cp "$T/smartd.conf" "$T/first"; run; cmp -s "$T/smartd.conf" "$T/first" && ok "second run changes nothing" || no "not idempotent"
printf '/dev/sda -a -m me@example.com\nDEVICESCAN\n' > "$T/smartd.conf"; cp "$T/smartd.conf" "$T/mine"
run; cmp -s "$T/smartd.conf" "$T/mine" && ok "a hand-edited file is left alone" || no "overwrote custom config"
rm -f "$T/smartd.conf"; run && grep -q '^DEVICESCAN' "$T/smartd.conf" && ok "creates it when missing" || no "missing file"
[ "$fails" = 0 ] && echo "smartd: all good" || { echo "smartd: $fails FAILED"; exit 1; }
