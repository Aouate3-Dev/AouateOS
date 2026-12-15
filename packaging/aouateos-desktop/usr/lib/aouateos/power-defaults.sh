#!/bin/bash
# First login only: battery-friendly screen settings for XFCE on laptops.
# Dims and turns the screen off sooner on battery. Changes made later in
# Power Manager are left alone.
set -u
CFG=${XDG_CONFIG_HOME:-$HOME/.config}
DONE=$CFG/aouateos/power-defaults-done
[ -e "$DONE" ] && exit 0
ls /sys/class/power_supply/BAT* >/dev/null 2>&1 || exit 0   # desktops and servers: nothing to do
command -v xfconf-query >/dev/null 2>&1 || exit 0
q() { xfconf-query -c xfce4-power-manager -p "/xfce4-power-manager/$1" -n -t "$2" -s "$3" >/dev/null 2>&1 || true; }
q blank-on-battery int 5
q dpms-on-battery-sleep uint 5
q dpms-on-battery-off uint 10
q dpms-enabled bool true
mkdir -p "$(dirname "$DONE")"; touch "$DONE"
