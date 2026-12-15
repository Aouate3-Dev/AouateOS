#!/usr/bin/env bash
# start-icon.sh with a temporary home and a stub xfconf-query that lists panel plugins.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-desktop/usr/lib/aouateos/start-icon.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
cat > "$T/bin/xfconf-query" <<STUB
#!/bin/sh
case "\$*" in
  *"-p /panels/panel-1/plugin-ids"*) echo 1; exit 0 ;;
  *"-l -v"*) printf '/plugins/plugin-1                              applicationsmenu\n/plugins/plugin-2                              tasklist\n/plugins/plugin-5                              clock\n'; exit 0 ;;
  *"-s aouateos"* | *"-s Menu"*) echo "\$*" >> "$T/set"; exit 0 ;;
esac
exit 0
STUB
chmod +x "$T/bin/xfconf-query"
export XDG_CURRENT_DESKTOP=XFCE PATH=$T/bin:$PATH HOME=$T/home XDG_CONFIG_HOME=$T/home/.config
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
"$S"
chk "icon and title set on the menu plugin only" '[ "$(wc -l < "$T/set")" = 2 ] && grep -q "plugin-1/button-icon" "$T/set" && grep -q "plugin-1/button-title.* Menu" "$T/set" && ! grep -q "plugin-2" "$T/set"'
chk "done marker written" '[ -e "$T/home/.config/aouateos/start-icon.done" ]'
rm "$T/set"; "$S"
chk "second run leaves the user alone" '[ ! -e "$T/set" ]'
# Cinnamon: edits the menu applet's JSON.
d=$T/home/.config/cinnamon/spices/menu@cinnamon.org; mkdir -p "$d"
echo '{"menu-icon-custom":{"value":false},"menu-icon":{"value":"x"},"menu-label":{"value":"Menu"}}' > "$d/1.json"
rm -f "$T/home/.config/aouateos/start-icon.done"
XDG_CURRENT_DESKTOP=X-Cinnamon "$S"
chk "cinnamon applet icon set" 'python3 -c "import json,sys; d=json.load(open(sys.argv[1])); assert d[\"menu-icon\"][\"value\"]==\"aouateos\" and d[\"menu-icon-custom\"][\"value\"] is True" "$d/1.json"'
exit $fail
