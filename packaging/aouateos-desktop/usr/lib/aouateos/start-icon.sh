#!/bin/bash
# Put the AouateOS "A" (and, where the menu has a label, the word "Menu") on the
# start-menu button of XFCE, Cinnamon and KDE Plasma, once per user at login.
# After that the user's own choice is left alone.
set -u
marker=${XDG_CONFIG_HOME:-$HOME/.config}/aouateos/start-icon.done
[ -e "$marker" ] && exit 0
done_ok() { mkdir -p "$(dirname "$marker")" && : >"$marker"; }

xfce() {
    command -v xfconf-query >/dev/null 2>&1 || exit 0
    local X="xfconf-query -c xfce4-panel" set_any=0 prop type
    # The panel needs a moment to start at login; if it isn't configured, try next login.
    for _ in $(seq 1 20); do $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 && break; sleep 1; done
    $X -p /panels/panel-1/plugin-ids >/dev/null 2>&1 || exit 0
    while read -r prop type; do
        case "$type" in applicationsmenu | whiskermenu) ;; *) continue ;; esac
        $X -p "$prop/button-icon" -n -t string -s aouateos && set_any=1
        $X -p "$prop/button-title" -n -t string -s Menu
    done < <($X -l -v 2>/dev/null | sed -n 's#^\(/plugins/plugin-[0-9][0-9]*\)  *\(.*\)$#\1 \2#p')
    [ "$set_any" = 1 ] && done_ok
}

cinnamon() {
    # The menu applet keeps its settings in a JSON file that appears once it has run.
    local dir=${XDG_CONFIG_HOME:-$HOME/.config}/cinnamon/spices/menu@cinnamon.org f changed=0
    for _ in $(seq 1 20); do compgen -G "$dir/*.json" >/dev/null && break; sleep 1; done
    for f in "$dir"/*.json; do
        [ -e "$f" ] || continue
        python3 - "$f" <<'PY' && changed=1
import json, sys
p = sys.argv[1]
d = json.load(open(p))
ok = False
for key, val in (("menu-icon-custom", True), ("menu-icon", "aouateos"), ("menu-label", "Menu")):
    if key in d and isinstance(d[key], dict):
        d[key]["value"] = val
        ok = True
if not ok:
    sys.exit(1)
json.dump(d, open(p, "w"), indent=4)
PY
    done
    [ "$changed" = 1 ] && done_ok
}

kde() {
    local q
    q=$(command -v qdbus6 || command -v qdbus-qt6 || command -v qdbus || true)
    [ -n "$q" ] || exit 0
    for _ in $(seq 1 30); do "$q" org.kde.plasmashell /PlasmaShell >/dev/null 2>&1 && break; sleep 1; done
    "$q" org.kde.plasmashell /PlasmaShell org.kde.PlasmaShell.evaluateScript '
for (var p of panels()) { for (var w of p.widgets()) {
  if (w.type == "org.kde.plasma.kickoff" || w.type == "org.kde.plasma.kicker" || w.type == "org.kde.plasma.kickerdash") {
    w.currentConfigGroup = ["General"]; w.writeConfig("icon", "aouateos"); w.reloadConfig(); } } }' >/dev/null 2>&1 && done_ok
}

case "${XDG_CURRENT_DESKTOP:-}" in
*XFCE*) xfce ;;
*Cinnamon*) cinnamon ;;
*KDE*) kde ;;
esac
exit 0
