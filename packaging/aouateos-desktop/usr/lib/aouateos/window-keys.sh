#!/bin/bash
# Windows-style keyboard shortcuts, once per user at login (after that they are yours to change):
#   Super+Left / Right   snap the window to the left / right half
#   Super+Up / Down      maximize / minimize
#   Super+D  show the desktop     Super+E  files     Super+L  lock     Super+H  voice typing
# KDE Plasma and Cinnamon already snap windows with Super+arrows, so only Super+H is added there.
set -u
marker=${XDG_CONFIG_HOME:-$HOME/.config}/aouateos/window-keys.done
[ -e "$marker" ] && exit 0
done_ok() { mkdir -p "$(dirname "$marker")" && : >"$marker"; }

xfce() {
    command -v xfconf-query >/dev/null 2>&1 || exit 0
    local X="xfconf-query -c xfce4-keyboard-shortcuts" k a
    for _ in $(seq 1 20); do xfconf-query -c xfwm4 -l >/dev/null 2>&1 && break; sleep 1; done
    for pair in "<Super>Left:tile_left_key" "<Super>Right:tile_right_key" "<Super>Up:maximize_window_key" \
        "<Super>Down:hide_window_key" "<Super>d:show_desktop_key"; do
        k=${pair%%:*}; a=${pair#*:}
        $X -p "/xfwm4/custom/$k" -n -t string -s "$a"
    done
    $X -p "/commands/custom/<Super>h" -n -t string -s "aouateos-dictate toggle"
    $X -p "/commands/custom/<Super>e" -n -t string -s "exo-open --launch FileManager"
    $X -p "/commands/custom/<Super>l" -n -t string -s "xflock4"
    done_ok
}

cinnamon() {
    command -v gsettings >/dev/null 2>&1 || exit 0
    local base=org.cinnamon.desktop.keybindings key=/org/cinnamon/desktop/keybindings/custom-keybindings/aouateos-dictate/
    local list; list=$(gsettings get $base custom-list 2>/dev/null) || exit 0
    case "$list" in *aouateos-dictate*) ;; *)
        if [ "$list" = "@as []" ] || [ "$list" = "[]" ]; then list="['aouateos-dictate']"
        else list="${list%]}, 'aouateos-dictate']"; fi
        gsettings set $base custom-list "$list" ;;
    esac
    gsettings set $base.custom-keybinding:$key name "Voice typing"
    gsettings set $base.custom-keybinding:$key command "aouateos-dictate toggle"
    gsettings set $base.custom-keybinding:$key binding "['<Super>h']"
    done_ok
}

kde() {
    local kw; kw=$(command -v kwriteconfig6 || command -v kwriteconfig5 || true)
    [ -n "$kw" ] || exit 0
    "$kw" --file kglobalshortcutsrc --group services --group aouateos-dictate.desktop --key _launch "Meta+H"
    done_ok
}

case "${XDG_CURRENT_DESKTOP:-}" in
*XFCE*) xfce ;;
*Cinnamon*) cinnamon ;;
*KDE*) kde ;;
esac
exit 0
