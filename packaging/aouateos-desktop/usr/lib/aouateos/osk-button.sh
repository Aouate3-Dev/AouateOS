#!/bin/bash
# XFCE, once per user at login, on touchscreen installs: put a keyboard button on the panel
# (a launcher that runs "aouateos-osk toggle"), just before the clock. After that the user's
# own panel layout is left alone.
set -u
[ -e /etc/aouateos/touch-kit ] || exit 0
command -v xfconf-query >/dev/null 2>&1 || exit 0
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
marker=$cfg/aouateos/osk-button.done
[ -e "$marker" ] && exit 0
X="xfconf-query -c xfce4-panel"
desktop=${AOUATEOS_OSK_DESKTOP:-/usr/share/aouateos/touch/aouateos-keyboard.desktop}
[ -f "$desktop" ] || exit 0

# The panel needs a moment to start at login; if it isn't configured yet, try next login.
for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
$X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
mkdir -p "$cfg/aouateos"

# Already there (a launcher that runs aouateos-osk)? Then nothing to do.
if grep -rqs 'aouateos-osk' "$cfg"/xfce4/panel/launcher-*/ 2>/dev/null; then : >"$marker"; exit 0; fi

mapfile -t ids < <($X -p /panels/panel-1/plugin-ids 2>/dev/null | grep -E '^[0-9]+$')
[ "${#ids[@]}" -gt 0 ] || exit 0
max=$($X -l 2>/dev/null | sed -n 's#^/plugins/plugin-\([0-9][0-9]*\).*#\1#p' | sort -n | tail -n1)
new=$(( ${max:-0} + 1 ))

out=() placed=0
for id in "${ids[@]}"; do
    if [ "$placed" = 0 ] && [ "$($X -p "/plugins/plugin-$id" 2>/dev/null)" = clock ]; then
        out+=("$new"); placed=1
    fi
    out+=("$id")
done
[ "$placed" = 1 ] || out+=("$new")

dir=$cfg/xfce4/panel/launcher-$new
mkdir -p "$dir"
cp "$desktop" "$dir/aouateos-keyboard.desktop"
$X -p "/plugins/plugin-$new" -n -t string -s launcher || exit 0
$X -p "/plugins/plugin-$new/items" -n -a -t string -s aouateos-keyboard.desktop || exit 0
args=()
for id in "${out[@]}"; do args+=(-t int -s "$id"); done
$X -p /panels/panel-1/plugin-ids -a "${args[@]}" || exit 0
: >"$marker"
xfce4-panel -r >/dev/null 2>&1 &
