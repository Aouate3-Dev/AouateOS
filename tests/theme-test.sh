#!/usr/bin/env bash
# aouateos-theme with a temporary home, fake theme folders and stub xfconf/gsettings.
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-desktop/usr/bin/aouateos-theme
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home/.config/gtk-3.0" "$T/themes"
printf '[Settings]\ngtk-font-name=Sans 10\n' > "$T/home/.config/gtk-3.0/settings.ini"
printf '#!/bin/sh\necho "$*" >> "%s/xfconf"\n' "$T" > "$T/bin/xfconf-query"
printf '#!/bin/sh\necho "$*" >> "%s/gsettings"\n' "$T" > "$T/bin/gsettings"
chmod +x "$T/bin/xfconf-query" "$T/bin/gsettings"
export PATH=$T/bin:$PATH HOME=$T/home XDG_CONFIG_HOME=$T/home/.config AOUATEOS_THEMES=$T/themes
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
ini=$T/home/.config/gtk-3.0/settings.ini
"$S" apply
chk "first login is dark" '[ "$("$S" status)" = dark ]'
chk "dark preference set without extra themes" 'grep -q "^gtk-application-prefer-dark-theme=1" "$ini" && grep -q "^gtk-theme-name=Adwaita$" "$ini"'
chk "other settings kept" 'grep -q "^gtk-font-name=Sans 10" "$ini"'
chk "gtk4 dark preference" 'grep -q "prefer-dark-theme=1" "$T/home/.config/gtk-4.0/settings.ini"'
chk "xfce theme set" 'grep -q "xsettings -p /Net/ThemeName" "$T/xfconf"'
chk "color scheme set" 'grep -q "color-scheme prefer-dark" "$T/gsettings"'
XDG_CURRENT_DESKTOP=X-Cinnamon "$S" dark >/dev/null
chk "cinnamon theme set" 'grep -q "org.cinnamon.desktop.interface gtk-theme" "$T/gsettings"'
printf '#!/bin/sh\necho "$*" >> "%s/plasma"\n' "$T" > "$T/bin/plasma-apply-colorscheme"; chmod +x "$T/bin/plasma-apply-colorscheme"
XDG_CURRENT_DESKTOP=KDE "$S" light >/dev/null
chk "kde colour scheme set" 'grep -q "BreezeLight" "$T/plasma"'
"$S" dark >/dev/null
mkdir "$T/themes/Greybird-dark" "$T/themes/Greybird"
"$S" dark >/dev/null
chk "uses Greybird-dark when installed" 'grep -q "^gtk-theme-name=Greybird-dark" "$ini" && grep -q "/general/theme.*Greybird-dark" "$T/xfconf"'
"$S" light >/dev/null
chk "light mode" '[ "$("$S" status)" = light ] && grep -q "prefer-dark-theme=0" "$ini" && grep -q "^gtk-theme-name=Greybird$" "$ini"'
"$S" apply
chk "apply keeps the user's light choice" '[ "$("$S" status)" = light ]'
"$S" >/dev/null
chk "no argument toggles back to dark" '[ "$("$S" status)" = dark ]'
chk "bad argument is refused" '! "$S" purple >/dev/null 2>&1'
[ "$fail" = 0 ] && echo "theme ok"; exit "$fail"
