#!/bin/bash
# aouateos-brand: codes, brands, and what applying one changes (in a scratch copy of the tree).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
TOOL=$PWD/packaging/aouateos-branding/usr/sbin/aouateos-brand
fail=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cp -a packaging/aouateos-branding "$t/root"
export AOUATEOS_ROOT="$t/root"

# --- codes ---
[ "$("$TOOL" check potato)" = brenduhnet ] && ok "potato unlocks brenduhnet" || bad "potato"
[ "$("$TOOL" check '  PoTaTo ')" = brenduhnet ] && ok "codes ignore case and spaces" || bad "case"
for c in "" " " potat potatoes "potato;id" "../potato"; do
    if "$TOOL" check "$c" >/dev/null 2>&1; then bad "code '$c' must not work"; else ok "code '$c' rejected"; fi
done
grep -q potato "$t/root/usr/share/aouateos/brands/codes" && bad "code list contains the plain code" || ok "code list holds only a hash"

# --- standard look ---
"$TOOL" apply aouateos --quiet >/dev/null 2>&1 && ok "apply standard" || bad "apply standard"
[ "$(readlink "$t/root/etc/aouateos/brand.d/wallpaper.png")" = /usr/share/backgrounds/aouateos/default.png ] && ok "standard wallpaper link" || bad "standard wallpaper link"
[ -L "$t/root/etc/os-release" ] && ok "standard os-release is the package file" || bad "os-release link"
[ ! -e "$t/root/etc/default/grub.d/95-aouateos-brand.cfg" ] && ok "no GRUB override for the standard look" || bad "grub override"
grep -q '^AouateOS ' "$t/root/etc/issue" && ok "standard banner" || bad "banner"

# --- BrenduhNet ---
out=$("$TOOL" code potato 2>&1); [ $? -eq 0 ] && ok "code potato applies ($out)" || bad "code potato: $out"
R=$t/root
[ "$(cat "$R/etc/aouateos/brand")" = brenduhnet ] && ok "brand recorded" || bad "brand record"
[ ! -L "$R/etc/os-release" ] && grep -q '^NAME="BrenduhNet OS"$' "$R/etc/os-release" && ok "os-release says BrenduhNet OS" || bad "os-release name"
grep -q '^PRETTY_NAME="BrenduhNet OS 0.1.0"$' "$R/etc/os-release" && ok "pretty name keeps the version" || bad "pretty name: $(grep PRETTY "$R/etc/os-release")"
grep -q '^ID=aouateos$' "$R/etc/os-release" && ok "ID stays aouateos (scripts rely on it)" || bad "ID changed"
grep -q '^VARIANT_ID=brenduhnet$' "$R/etc/os-release" && ok "variant recorded" || bad "variant"
grep -q BrenduhNet "$R/etc/issue" && ok "console banner rebranded" || bad "banner"
grep -q '^GRUB_DISTRIBUTOR="BrenduhNet"$' "$R/etc/default/grub.d/95-aouateos-brand.cfg" && ok "GRUB name" || bad "grub name"
grep -q 'themes/brenduhnet/theme.txt' "$R/etc/default/grub.d/95-aouateos-brand.cfg" && ok "GRUB theme" || bad "grub theme"
[ "$(readlink "$R/etc/aouateos/brand.d/wallpaper.png")" = /usr/share/aouateos/brands/brenduhnet/wallpaper.png ] && ok "wallpaper link" || bad "wallpaper link"
[ "$(readlink "$R/etc/aouateos/brand.d/login.png")" = /usr/share/aouateos/brands/brenduhnet/login.png ] && ok "login link" || bad "login link"
python3 -I - "$R/etc/aouateos/brand.d/brand.json" <<'PY' && ok "brand.json is valid" || bad "brand.json"
import json, sys
j = json.load(open(sys.argv[1]))
assert j["id"] == "brenduhnet" and j["name"] == "BrenduhNet OS" and j["accent"] == "#f59e0b" and j["default"] is False, j
PY
for px in 16 48 256; do [ -s "$R/usr/local/share/icons/hicolor/${px}x${px}/apps/aouateos.png" ] || bad "start-menu icon $px"; done
[ -s "$R/usr/local/share/icons/hicolor/scalable/apps/aouateos.svg" ] && ok "start-menu icon override" || bad "icon svg"
st=$("$TOOL" status); case "$st" in *"BrenduhNet OS (brenduhnet)"*) ok "status" ;; *) bad "status: $st" ;; esac
ls_=$("$TOOL" list); case "$ls_" in *"* brenduhnet"*) ok "list marks the brand in use" ;; *) bad "list: $ls_" ;; esac
before=$(md5sum "$R/etc/os-release"); "$TOOL" apply --quiet >/dev/null 2>&1; [ "$before" = "$(md5sum "$R/etc/os-release")" ] && ok "re-apply keeps the current brand" || bad "re-apply"

# --- back to standard ---
"$TOOL" reset >/dev/null 2>&1 && ok "reset" || bad "reset"
[ -L "$R/etc/os-release" ] && [ ! -e "$R/etc/default/grub.d/95-aouateos-brand.cfg" ] && [ ! -e "$R/usr/local/share/icons/hicolor/scalable/apps/aouateos.svg" ] \
    && ok "reset restores os-release, GRUB and the icon" || bad "reset cleanup"
grep -q '^AouateOS ' "$R/etc/issue" && ok "banner back to AouateOS" || bad "banner after reset"

# --- unsafe brand definitions are refused ---
mkdir -p "$R/usr/share/aouateos/brands/evil"
cp "$R/usr/share/aouateos/brands/aouateos/brand.conf" "$R/usr/share/aouateos/brands/evil/brand.conf"
sed -i 's/^ID=.*/ID=evil/; s/^NAME=.*/NAME=Evil$(touch \/tmp\/pwned)/' "$R/usr/share/aouateos/brands/evil/brand.conf"
"$TOOL" apply evil >/dev/null 2>&1 && bad "odd NAME accepted" || ok "odd NAME refused"
sed -i 's/^NAME=.*/NAME=Evil/; s/^ACCENT=.*/ACCENT=red;}/' "$R/usr/share/aouateos/brands/evil/brand.conf"
"$TOOL" apply evil >/dev/null 2>&1 && bad "bad color accepted" || ok "bad color refused"
"$TOOL" apply '../aouateos' >/dev/null 2>&1 && bad "path in brand id accepted" || ok "path in brand id refused"
[ ! -e /tmp/pwned ] && ok "nothing was executed" || bad "command ran"

[ "$fail" = 0 ] && echo "brand checks ok"
exit "$fail"
