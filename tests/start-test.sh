#!/bin/bash
# The tile Start menu: its plain logic, and the script that puts it on the XFCE panel (stub xfconf-query).
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-desktop/usr/bin/aouateos-start
ST=$ROOT/packaging/aouateos-desktop/usr/lib/aouateos/start-tiles.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fail=1; }
out=$(python3 - "$S" "$T" <<'PYEND'
import importlib.machinery, importlib.util, sys, os, json
l = importlib.machinery.SourceFileLoader("st", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("st", l)); l.exec_module(m)
T = sys.argv[2]
bad = []
def c(ok, name):
    if not ok: bad.append(name)
# groups
c(m.group_of("Network;WebBrowser;") == "Internet" and m.group_of("Game;ActionGame;") == "Games" and m.group_of("GTK;Settings;HardwareSettings;Network;") == "Settings", "groups")
c(m.group_of("") == "Other" and m.group_of("Weird;") == "Other" and m.group_of("Utility;TextEditor;") == "Tools" and m.group_of("AudioVideo;Player;") == "Media", "fallbacks")
# search
apps = [{"id": "a", "name": "Firefox", "generic": "Web Browser", "keywords": "internet;www", "comment": "Browse the web"},
        {"id": "b", "name": "Files", "generic": "File Manager", "keywords": "folder", "comment": ""},
        {"id": "c", "name": "Terminal", "generic": "Terminal Emulator", "keywords": "shell;console", "comment": "Use the command line"},
        {"id": "d", "name": "LibreOffice Writer", "generic": "Word Processor", "keywords": "", "comment": ""}]
c([a["id"] for a in m.search(apps, "fi")] == ["b", "a", "d"], "prefix matches first (ties in name order), then matches inside a name")
c([a["id"] for a in m.search(apps, "writer")] == ["d"], "word inside a name")
c([a["id"] for a in m.search(apps, "shell")] == ["c"] and [a["id"] for a in m.search(apps, "browser")] == ["a"], "keywords and generic name")
c(m.search(apps, "zzz") == [] and m.search(apps, "  ") == [], "no match, empty query")
c([a["id"] for a in m.search(apps, "office writer")] == ["d"] and m.search(apps, "office nothing") == [], "every word has to match")
# recent and pins
c(m.touch_recent(["x", "y", "z"], "y") == ["y", "x", "z"] and len(m.touch_recent([str(i) for i in range(20)], "n")) == m.MAX_RECENT, "recent list")
c(m.toggle_pin(["a"], "b") == ["a", "b"] and m.toggle_pin(["a", "b"], "a") == ["b"], "pin and unpin")
# config
p = os.path.join(T, "cfg", "start.json")
c(m.load_config(p) == m.DEFAULT_CONFIG and m.load_config(p)["pinned"] is None, "defaults when there is no file")
m.save_config({"size": "large", "show_recent": False, "pinned": ["a.desktop"], "recent": ["b.desktop"]}, p)
g = m.load_config(p)
c(g["size"] == "large" and g["show_recent"] is False and g["pinned"] == ["a.desktop"], "config round trip")
open(p, "w").write(json.dumps({"size": "huge", "show_recent": "yes", "pinned": "x", "recent": [1, "r"]}))
g = m.load_config(p)
c(g["size"] == "medium" and g["show_recent"] is True and g["pinned"] is None and g["recent"] == ["r"], "odd values in the file are ignored")
open(p, "w").write("not json")
c(m.load_config(p)["size"] == "medium", "a broken file falls back to defaults")
# sizes
t, i, f = m.tile_metrics("medium", 1.75)
c(t > m.tile_metrics("small", 1.75)[0] and t < m.tile_metrics("large", 1.75)[0] and i < t and m.tile_metrics("bogus", 1.0) == m.tile_metrics("medium", 1.0), "tile sizes")
c(m.compute_scale(1920, 1200, 217) >= 1.5 and m.compute_scale(1920, 1080, 527) == 1.0, "scale from the screen")
css = m.make_css(m.read_brand(T + "/nowhere"), 2.0).decode()
c("$" not in css and "#4da3ff" in css, "style filled in")
print("fine" if not bad else "BAD: " + ", ".join(bad))
PYEND
)
[ "$out" = fine ] && ok "tile Start logic" || no "logic: $out"
# start-tiles.sh against a stub xfconf-query
cat > "$T/xq" <<'PYEND'
#!/usr/bin/python3
import json, os, sys
db = os.environ["XSTUB"]
d = json.load(open(db)) if os.path.exists(db) else {}
a = sys.argv[1:]
chan = a[a.index("-c") + 1]
def val(flag):
    return a[a.index(flag) + 1] if flag in a else None
prop = val("-p")
if "-l" in a:
    for k in sorted(d):
        if k.startswith(chan + ":"):
            v = d[k]
            print(f"{k[len(chan) + 1:]:<40} {v if not isinstance(v, list) else ''}")
    sys.exit(0)
key = chan + ":" + prop
if "-r" in a:
    d.pop(key, None)
elif "-s" in a:
    vals = [a[i + 1] for i, x in enumerate(a) if x == "-s"]
    if "-n" not in a and key not in d:
        sys.exit(1)
    d[key] = vals if "-a" in a else vals[0]
else:
    if key not in d:
        print("Property does not exist", file=sys.stderr); sys.exit(1)
    v = d[key]
    print("\n".join(v) if isinstance(v, list) else v)
    sys.exit(0)
json.dump(d, open(db, "w"))
PYEND
chmod +x "$T/xq"
printf '[Desktop Entry]\nName=Menu\nExec=aouateos-start\n' > "$T/btn.desktop"
echo '{"xfce4-panel:/panels/panel-1/plugin-ids":["3","5"],"xfce4-panel:/plugins/plugin-3":"applicationsmenu","xfce4-panel:/plugins/plugin-5":"clock"}' > "$T/x.json"
E() { XSTUB=$T/x.json AOUATEOS_XFCONF=$T/xq AOUATEOS_NO_RESTART=1 AOUATEOS_START_DESKTOP=$T/btn.desktop XDG_CONFIG_HOME=$T/home bash "$ST" "$@"; }
get() { python3 -c "import json,sys;d=json.load(open('$T/x.json'));print(d.get(sys.argv[1],'-'))" "$1"; }
[ "$(E status)" = off ] && ok "status off before" || no "status before"
E enable
[ "$(get xfce4-panel:/plugins/plugin-3)" = launcher ] && [ "$(get xfce4-panel:/plugins/plugin-3/aouateos-was)" = applicationsmenu ] && [ "$(get xfce4-panel:/plugins/plugin-5)" = clock ] && ok "the menu button becomes the tile launcher, other plugins untouched" || no "enable"
[ -f "$T/home/xfce4/panel/launcher-3/aouateos-start-button.desktop" ] && [ "$(get xfce4-keyboard-shortcuts:/commands/custom/Super_L)" = aouateos-start ] && ok "launcher file and Super key set" || no "launcher file / Super key"
[ "$(E status)" = on ] && ok "status on" || no "status on"
E enable; [ "$(get xfce4-panel:/plugins/plugin-3/aouateos-was)" = applicationsmenu ] && ok "enable twice is harmless" || no "enable twice"
E disable
[ "$(get xfce4-panel:/plugins/plugin-3)" = applicationsmenu ] && [ "$(get xfce4-keyboard-shortcuts:/commands/custom/Super_L)" = - ] && [ ! -d "$T/home/xfce4/panel/launcher-3" ] && [ "$(E status)" = off ] && ok "disable restores the classic menu and the Super key" || no "disable"
E auto; [ "$(get xfce4-panel:/plugins/plugin-3)" = applicationsmenu ] && ok "auto respects an earlier 'off'" || no "auto after off"
rm -f "$T/home/aouateos/start-tiles.off"; E auto
[ "$(get xfce4-panel:/plugins/plugin-3)" = launcher ] && ok "auto switches it on the first time" || no "auto first time"
# In PyGObject a method called do_<name> overrides the GApplication hook of that name: a "do_shutdown"
# used to run (and ask "Shut down now?") whenever the menu quit. Only do_activate may be named that way.
extra=$(grep -oE '^ +def do_[a-z_]+' "$ROOT/packaging/aouateos-desktop/usr/bin/aouateos-start" | grep -v 'do_activate' || true)
[ -z "$extra" ] && ok "no method is named like a GApplication hook (do_shutdown, do_startup ...)" || no "hook-named methods: $extra"
for f in aouateos-start.desktop aouateos-start-settings.desktop; do [ -f "$ROOT/packaging/aouateos-desktop/usr/share/applications/$f" ] || no "missing $f"; done
exit $fail
