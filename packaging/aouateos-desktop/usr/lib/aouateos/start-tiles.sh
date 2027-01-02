#!/bin/bash
# XFCE: make the panel's Start button open the tile menu (aouateos-start), and the Super key too.
#   start-tiles.sh auto      once per user at login, unless they switched it off
#   start-tiles.sh enable    switch the tile Start menu on
#   start-tiles.sh disable   back to the classic XFCE menu
#   start-tiles.sh status    prints "on" or "off"
# The old menu button keeps its place in the panel: only its type changes, and it is remembered.
set -u
cmd=${1:-auto}
cfg=${XDG_CONFIG_HOME:-$HOME/.config}
marker=$cfg/aouateos/start-tiles.done
off=$cfg/aouateos/start-tiles.off
desktop=${AOUATEOS_START_DESKTOP:-/usr/share/aouateos/start/aouateos-start-button.desktop}
XQ=${AOUATEOS_XFCONF:-xfconf-query}
command -v "$XQ" >/dev/null 2>&1 || { [ "$cmd" = status ] && echo off; exit 0; }
P="$XQ -c xfce4-panel"
K="$XQ -c xfce4-keyboard-shortcuts"

plugins() {   # "id type" for every plugin
    $P -l -v 2>/dev/null | sed -n 's#^/plugins/plugin-\([0-9][0-9]*\) \+\([a-z0-9-]*\)$#\1 \2#p'
}
restart_panel() { [ -n "${AOUATEOS_NO_RESTART:-}" ] || { xfce4-panel -r >/dev/null 2>&1 & }; }

case "$cmd" in
status)
    if plugins | while read -r id _; do $P -p "/plugins/plugin-$id/aouateos-was" >/dev/null 2>&1 && echo yes; done | grep -q yes; then echo on; else echo off; fi
    ;;
auto)
    [ -e "$marker" ] || [ -e "$off" ] && exit 0
    exec "$0" enable
    ;;
enable)
    [ -f "$desktop" ] || exit 0
    for _ in $(seq 1 20); do $P -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
    $P -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
    mkdir -p "$cfg/aouateos"
    rm -f "$off"
    changed=0
    while read -r id type; do
        case "$type" in applicationsmenu | whiskermenu) ;; *) continue ;; esac
        dir=$cfg/xfce4/panel/launcher-$id
        mkdir -p "$dir"
        cp "$desktop" "$dir/aouateos-start-button.desktop"
        $P -p "/plugins/plugin-$id/aouateos-was" -n -t string -s "$type" || continue
        $P -p "/plugins/plugin-$id/items" -n -a -t string -s aouateos-start-button.desktop || continue
        $P -p "/plugins/plugin-$id" -t string -s launcher || continue
        changed=1
    done < <(plugins)
    $K -p /commands/custom/Super_L -n -t string -s aouateos-start >/dev/null 2>&1
    : >"$marker"
    [ "$changed" = 1 ] && restart_panel
    ;;
disable)
    mkdir -p "$cfg/aouateos"
    : >"$off"
    changed=0
    while read -r id _; do
        was=$($P -p "/plugins/plugin-$id/aouateos-was" 2>/dev/null) || continue
        [ -n "$was" ] || continue
        $P -p "/plugins/plugin-$id" -t string -s "$was"
        $P -p "/plugins/plugin-$id/items" -r >/dev/null 2>&1
        $P -p "/plugins/plugin-$id/aouateos-was" -r >/dev/null 2>&1
        rm -rf "$cfg/xfce4/panel/launcher-$id"
        changed=1
    done < <(plugins)
    $K -p /commands/custom/Super_L -r >/dev/null 2>&1
    rm -f "$marker"
    [ "$changed" = 1 ] && restart_panel
    ;;
*) echo "usage: start-tiles.sh auto|enable|disable|status" >&2; exit 2 ;;
esac
exit 0
