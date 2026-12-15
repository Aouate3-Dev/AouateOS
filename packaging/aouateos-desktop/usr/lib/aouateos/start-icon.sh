#!/bin/bash
# XFCE: put the AouateOS "A" and the label "Menu" on the start-menu button, once per user, at login.
# After that the user's own choice (Properties > Icon) is left alone.
set -u
command -v xfconf-query >/dev/null 2>&1 || exit 0
marker=${XDG_CONFIG_HOME:-$HOME/.config}/aouateos/start-icon.done
[ -e "$marker" ] && exit 0
X="xfconf-query -c xfce4-panel"
# The panel needs a moment to start at login; if it isn't configured, try next login.
for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
$X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
set_any=0
while read -r prop type; do
    case "$type" in applicationsmenu | whiskermenu) ;; *) continue ;; esac
    $X -p "$prop/button-icon" -n -t string -s aouateos && set_any=1
    $X -p "$prop/button-title" -n -t string -s Menu
done < <($X -l -v 2>/dev/null | sed -n 's#^\(/plugins/plugin-[0-9][0-9]*\)  *\(.*\)$#\1 \2#p')
[ "$set_any" = 1 ] || exit 0
mkdir -p "$(dirname "$marker")" && : >"$marker"
