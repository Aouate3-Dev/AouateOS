#!/bin/bash
# aouateos-buttons: decision logic, config handling, autostart entry, tablet power preset wiring.
set -u
cd "$(dirname "$0")/.." || exit 1
B=packaging/aouateos-desktop/usr/bin/aouateos-buttons
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
export XDG_CONFIG_HOME=$T/cfg HOME=$T/home

out=$(python3 "$B" --selftest 2>&1) && ok "decision logic" || no "decision logic: $out"

out=$(python3 "$B" list); case "$out" in *"menu"*"not learned yet"*"volume-up"*"key:115"*) ok "list shows defaults" ;; *) no "list: $out" ;; esac
python3 "$B" set menu keyboard >/dev/null && python3 "$B" set p1 "cmd:xfce4-terminal --hold" >/dev/null
out=$(python3 "$B" list); case "$out" in *"p1"*"cmd:xfce4-terminal --hold"*) ok "set saves a command" ;; *) no "set: $out" ;; esac
[ -f "$XDG_CONFIG_HOME/aouateos/buttons.conf" ] && grep -q '^p1 = ' "$XDG_CONFIG_HOME/aouateos/buttons.conf" && ok "config file written" || no "config file"
python3 "$B" set p2 not-an-action >/dev/null 2>&1 && no "bad action refused" || ok "bad action refused"
python3 "$B" actions | grep -q '^keyboard$' && ok "actions listed" || no "actions"
python3 "$B" bogus >/dev/null 2>&1; [ $? -eq 2 ] && ok "unknown command is an error" || no "unknown command"

out=$(python3 packaging/aouateos-desktop/usr/bin/aouateos-power-menu --selftest 2>&1) && ok "power menu logic" || no "power menu logic: $out"
f=packaging/aouateos-desktop/etc/xdg/autostart/aouateos-buttons.desktop
grep -q '^Exec=/usr/bin/aouateos-buttons daemon' "$f" && ok "starts at login" || no "autostart entry"
grep -q 'xfce4-pulseaudio-plugin' packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/60-desktop.sh && grep -q 'xfce4-pulseaudio-plugin' updater/update.sh && ok "sound applet package installed on new and old installs" || no "sound applet package"
grep -q 'aouateos-hw set tablet on' packaging/aouateos-desktop/usr/lib/aouateos/firstboot.d/64-touch.sh && ok "tablet preset applied on touchscreen installs" || no "tablet preset hook"
[ -f packaging/aouateos-desktop/etc/xdg/autostart/aouateos-panel-power.desktop ] && [ -x packaging/aouateos-desktop/usr/lib/aouateos/panel-power.sh ] && ok "power button autostart" || no "power button autostart"
grep -q "^Exec=/usr/bin/aouateos-buttons gui" packaging/aouateos-desktop/usr/share/applications/aouateos-buttons.desktop && ok "settings window is in the menu" || no "menu entry"
exit "$fail"
