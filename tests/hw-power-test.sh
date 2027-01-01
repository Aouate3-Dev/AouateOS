#!/usr/bin/env bash
# aouateos-hw laptop/power-saving settings against a fake /sys and stub tools.
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-hw
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/ps/AC" "$T/ps/BAT0" "$T/nm"
echo Mains > "$T/ps/AC/type"; echo 1 > "$T/ps/AC/online"
echo Battery > "$T/ps/BAT0/type"; echo 100 > "$T/ps/BAT0/charge_control_end_threshold"; echo 96 > "$T/ps/BAT0/charge_control_start_threshold"
cat > "$T/bin/powerprofilesctl" <<E
#!/bin/sh
if [ "\$1" = set ]; then echo "\$2" >> "$T/profiles"; echo "\$2" > "$T/cur"; exit 0; fi
cat "$T/cur" 2>/dev/null || echo balanced
E
printf '#!/bin/sh\nexit 0\n' > "$T/bin/systemctl"
chmod +x "$T/bin/powerprofilesctl" "$T/bin/systemctl"
export PATH=$T/bin:$PATH AOUATEOS_HW_CONF=$T/hw.conf AOUATEOS_POWER_SUPPLY=$T/ps AOUATEOS_NM_CONF=$T/nm/ps.conf AOUATEOS_LOGIND_DROPIN=$T/logind.conf AOUATEOS_TUNE_DIR=$T/rick
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
if [ "$(id -u)" != 0 ]; then echo "skipped: needs root"; exit 0; fi
"$S" set laptop on
out=$("$S" status)
chk "laptop mode on" '[[ $out == *"laptopmode=on"* && $out == *"sleep=on"* && $out == *"lid=suspend"* && $out == *"wifisave=on"* ]]'
chk "wifi power save file" 'grep -q "wifi.powersave = 3" "$T/nm/ps.conf"'
chk "logind suspends on lid" 'grep -q "HandleLidSwitch=suspend" "$T/logind.conf"'
chk "charger plugged in keeps balanced" '[ "$(tail -1 "$T/profiles")" = balanced ]'
echo 0 > "$T/ps/AC/online"; "$S" power-run
chk "on battery switches to power-saver" '[ "$(tail -1 "$T/profiles")" = power-saver ]'
echo 1 > "$T/ps/AC/online"; "$S" power-run
chk "back on the charger returns to balanced" '[ "$(tail -1 "$T/profiles")" = balanced ]'
"$S" set chargelimit 80
chk "charge limit written" '[ "$(cat "$T/ps/BAT0/charge_control_end_threshold")" = 80 ] && [ "$(cat "$T/ps/BAT0/charge_control_start_threshold")" = 75 ]'
out=$("$S" status); chk "status shows the limit" '[[ $out == *"chargelimit=80"* ]]'
"$S" set chargelimit off
chk "charge limit off" '[ "$(cat "$T/ps/BAT0/charge_control_end_threshold")" = 100 ]'
chk "bad limit rejected" '! "$S" set chargelimit 20 2>/dev/null && ! "$S" set chargelimit 8x 2>/dev/null'
rm "$T/ps/BAT0/charge_control_end_threshold"
chk "no limit support is reported" '! "$S" set chargelimit 80 2>/dev/null'
"$S" set tablet on
out=$("$S" status)
chk "tablet preset" '[[ $out == *"tablet=on"* && $out == *"powerkey=suspend"* && $out == *"sleep=on"* && $out == *"lid=suspend"* ]]'
chk "logind suspends on the power button" 'grep -q "HandlePowerKey=suspend" "$T/logind.conf"'
"$S" set sleep off
chk "no sleep: power button falls back to power off" 'grep -q "HandlePowerKey=poweroff" "$T/logind.conf"'
chk "suspend key refused while sleep is off" '! "$S" set powerkey suspend 2>/dev/null'
"$S" set tablet off
out=$("$S" status); chk "tablet preset off" '[[ $out == *"tablet=off"* && $out == *"powerkey=poweroff"* ]]'
"$S" set powerkey tune >/dev/null
out=$("$S" status)
chk "tune mode: status" '[[ $out == *"powerkey=tune"* ]]'
chk "tune mode: logind leaves the button alone" 'grep -q "HandlePowerKey=ignore" "$T/logind.conf"'
chk "tune mode: folder and readme made" '[ -d "$T/rick" ] && grep -q roll.mid "$T/rick/README.txt"'
"$S" set powerkey tune-poweroff >/dev/null
chk "tune-poweroff accepted" 'grep -q "^powerkey=tune-poweroff" "$T/hw.conf"'
"$S" set powerkey poweroff
chk "back to power off: logind handles it again" 'grep -q "HandlePowerKey=poweroff" "$T/logind.conf"'
chk "odd power key value refused" '! "$S" set powerkey rickroll 2>/dev/null'
"$S" set laptop off
out=$("$S" status)
chk "laptop mode off" '[[ $out == *"laptopmode=off"* && $out == *"sleep=off"* && $out == *"wifisave=off"* ]]'
chk "wifi file removed" '[ ! -e "$T/nm/ps.conf" ]'
echo 0 > "$T/ps/AC/online"; : > "$T/profiles"; "$S" power-run
chk "no automatic switch when the mode is off" '[ ! -s "$T/profiles" ]'
[ "$fail" = 0 ] && echo "hw power ok"; exit "$fail"
