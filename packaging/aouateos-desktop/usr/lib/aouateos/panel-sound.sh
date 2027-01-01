#!/bin/bash
# XFCE, once per user at login: put the sound applet (volume slider, mute, output picker and
# the volume keys) on the panel, just before the clock. After that the user's own panel layout
# is left alone. Does nothing when the plugin isn't installed or is already on the panel.
set -u
command -v xfconf-query >/dev/null 2>&1 || exit 0
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
marker=$cfg/aouateos/sound-applet.done
[ -e "$marker" ] && exit 0
plugin=${AOUATEOS_PULSE_PLUGIN:-$(ls /usr/lib/*/xfce4/panel/plugins/libpulseaudio-plugin.so /usr/lib/xfce4/panel/plugins/libpulseaudio-plugin.so 2>/dev/null | head -n1)}
[ -n "$plugin" ] && [ -e "$plugin" ] || exit 0
X="xfconf-query -c xfce4-panel"

# The panel needs a moment to start at login; if it isn't configured yet, try next login.
for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
$X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
mkdir -p "$cfg/aouateos"

mapfile -t ids < <($X -p /panels/panel-1/plugin-ids 2>/dev/null | grep -E '^[0-9]+$')
[ "${#ids[@]}" -gt 0 ] || exit 0
for id in "${ids[@]}"; do
    if [ "$($X -p "/plugins/plugin-$id" 2>/dev/null)" = pulseaudio ]; then : >"$marker"; exit 0; fi
done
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

$X -p "/plugins/plugin-$new" -n -t string -s pulseaudio || exit 0
args=()
for id in "${out[@]}"; do args+=(-t int -s "$id"); done
$X -p /panels/panel-1/plugin-ids -a "${args[@]}" || exit 0
: >"$marker"
xfce4-panel -r >/dev/null 2>&1 &
