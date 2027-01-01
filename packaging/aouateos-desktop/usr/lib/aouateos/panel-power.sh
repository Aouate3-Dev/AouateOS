#!/bin/bash
# XFCE, once per user at login, on machines with a battery: put a "Power options" button on the
# panel (a launcher that runs aouateos-power-menu), just before the clock. After that the user's
# own panel layout is left alone.
set -u
ls "${AOUATEOS_POWER_SUPPLY:-/sys/class/power_supply}"/BAT* >/dev/null 2>&1 || exit 0
command -v xfconf-query >/dev/null 2>&1 || exit 0
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
marker=$cfg/aouateos/power-button.done
icon=${AOUATEOS_POWER_ICON:-/usr/share/aouateos/power/aouateos-power.svg}
if [ -e "$marker" ]; then
    # An earlier version used a battery icon, which looks like the charge meter: swap it once.
    changed=0
    for f in "$cfg"/xfce4/panel/launcher-*/aouateos-power.desktop; do
        [ -f "$f" ] && grep -q '^Icon=battery$' "$f" || continue
        sed -i "s#^Icon=battery\$#Icon=$icon#" "$f" && changed=1
    done
    [ "$changed" = 1 ] && command -v xfce4-panel >/dev/null 2>&1 && { xfce4-panel -r >/dev/null 2>&1 & }
    exit 0
fi
X="xfconf-query -c xfce4-panel"
desktop=${AOUATEOS_POWER_DESKTOP:-/usr/share/aouateos/power/aouateos-power.desktop}
[ -f "$desktop" ] || exit 0

# The panel needs a moment to start at login; if it isn't configured yet, try next login.
for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
$X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
mkdir -p "$cfg/aouateos"

# Already there (a launcher that runs aouateos-power-menu)? Then nothing to do.
if grep -rqs 'aouateos-power-menu' "$cfg"/xfce4/panel/launcher-*/ 2>/dev/null; then : >"$marker"; exit 0; fi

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
cp "$desktop" "$dir/aouateos-power.desktop"
$X -p "/plugins/plugin-$new" -n -t string -s launcher || exit 0
$X -p "/plugins/plugin-$new/items" -n -a -t string -s aouateos-power.desktop || exit 0
args=()
for id in "${out[@]}"; do args+=(-t int -s "$id"); done
$X -p /panels/panel-1/plugin-ids -a "${args[@]}" || exit 0
: >"$marker"
xfce4-panel -r >/dev/null 2>&1 &
