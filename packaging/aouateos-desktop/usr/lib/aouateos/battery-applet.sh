#!/bin/bash
# XFCE power setup, once per user, at login:
#  1. defaults that suit a machine that is also a server (lid and idle never
#     suspend it; a nearly empty battery shuts it down cleanly). These are set
#     here rather than shipped as a file because xfce4-power-manager owns its
#     own settings file and two packages can't ship the same path.
#  2. on machines with a battery, put the battery (power manager) plugin on
#     the panel. XFCE no longer shows the battery in the tray; a panel created
#     before the package was installed lacks the plugin.
set -u
command -v xfconf-query >/dev/null 2>&1 || exit 0
mkdir -p "${XDG_CONFIG_HOME:-$HOME/.config}/aouateos"

defaults_marker=${XDG_CONFIG_HOME:-$HOME/.config}/aouateos/power-defaults.done
if [ ! -e "$defaults_marker" ] && command -v xfce4-power-manager >/dev/null 2>&1; then
    P="xfconf-query -c xfce4-power-manager -n -t uint -p /xfce4-power-manager"
    ok=1
    $P/lid-action-on-ac -s 0 || ok=0
    $P/lid-action-on-battery -s 0 || ok=0
    $P/inactivity-on-ac -s 14 || ok=0
    $P/inactivity-on-battery -s 14 || ok=0
    $P/critical-power-level -s 7 || ok=0
    $P/critical-power-action -s 3 || ok=0
    [ "$ok" = 1 ] && touch "$defaults_marker"
fi

ls /sys/class/power_supply/BAT* >/dev/null 2>&1 || exit 0
X="xfconf-query -c xfce4-panel"
marker=${XDG_CONFIG_HOME:-$HOME/.config}/aouateos/battery-applet.done
[ -e "$marker" ] && exit 0

# The panel needs a moment to start at login; if it isn't configured, try next login.
for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
$X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
mkdir -p "$(dirname "$marker")"

if $X -lv 2>/dev/null | grep -q 'power-manager-plugin$'; then touch "$marker"; exit 0; fi

mapfile -t ids < <($X -p /panels/panel-1/plugin-ids 2>/dev/null | grep -E '^[0-9]+$')
[ "${#ids[@]}" -gt 0 ] || exit 0
max=$($X -l 2>/dev/null | sed -n 's#^/plugins/plugin-\([0-9][0-9]*\).*#\1#p' | sort -n | tail -n1)
new=$(( ${max:-0} + 1 ))

# Insert it just before the clock (or at the end if there is no clock).
out=() placed=0
for id in "${ids[@]}"; do
    if [ "$placed" = 0 ] && [ "$($X -p "/plugins/plugin-$id" 2>/dev/null)" = clock ]; then
        out+=("$new"); placed=1
    fi
    out+=("$id")
done
[ "$placed" = 1 ] || out+=("$new")

$X -p "/plugins/plugin-$new" -n -t string -s power-manager-plugin || exit 0
args=()
for id in "${out[@]}"; do args+=(-t int -s "$id"); done
$X -p /panels/panel-1/plugin-ids -a "${args[@]}" || exit 0
touch "$marker"
xfce4-panel -r >/dev/null 2>&1 &
