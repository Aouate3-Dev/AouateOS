#!/usr/bin/env bash
# The PIN login screen: its plain logic, and the wrapper that falls back to the old login screen.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
G=$ROOT/packaging/aouateos-desktop/usr/lib/aouateos/greeter
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0; ok() { echo "  PASS  $1"; }; no() { echo "  FAIL  $1"; fail=1; }
python3 -m py_compile "$G/aouateos-greeter.py" && ok "greeter compiles" || no "compile"
out=$(python3 - "$G/aouateos-greeter.py" "$T" <<'PYEND' 2>&1
import importlib.machinery, importlib.util, sys, os
l = importlib.machinery.SourceFileLoader("g", sys.argv[1]); m = importlib.util.module_from_spec(importlib.util.spec_from_loader("g", l)); l.exec_module(m)
t = sys.argv[2]
a = []
def c(ok, msg): a.append(msg) if not ok else None
c(m.pin_append("", "5") == "5" and m.pin_append("12345678", "9") == "12345678" and m.pin_append("1", "x") == "1", "pin_append")
c(m.pin_backspace("123") == "12" and m.pin_backspace("") == "", "backspace")
c(m.dots(0).count("\u25cb") == 8 and m.dots(6).count("\u25cf") == 6 and len(m.dots(0)) == len(m.dots(8)) and m.dots(0).count("\n") == 1, "dots")
c(not m.can_submit("123") and m.can_submit("1234") and m.can_submit("12345678") and not m.can_submit("123456789"), "can_submit")
c(m.key_to_digit("7") == "7" and m.key_to_digit("KP_3") == "3" and m.key_to_digit("a") == "" and m.key_to_digit("KP_Enter") == "", "key_to_digit")
open(t + "/pu", "w").write("chris\n\nburton\n")
c(m.read_pin_users(t + "/pu") == {"chris", "burton"} and m.read_pin_users(t + "/nope") == set(), "pin users list")
open(t + "/tf", "w").write("chris:4815\n")
c(m.read_test(t + "/tf") == ("chris", "4815") and m.read_test(t + "/nope") is None, "test file")
import json
d = t + "/brand"; os.makedirs(d)
open(d + "/brand.json", "w").write(json.dumps({"name": "BrenduhNet OS", "tagline": "Own Your Hardware", "accent": "#f59e0b", "accent2": "#fbbf24", "bg": "#07090c"}))
b = m.read_brand(d)
c(b["name"] == "BrenduhNet OS" and b["accent"] == "#f59e0b" and b["bg"] == "#07090c", "brand read")
open(d + "/brand.json", "w").write(json.dumps({"name": 'x"y', "accent": "red; evil", "bg": "#12345"}))
b = m.read_brand(d)
c(b["name"] == "AouateOS" and b["accent"] == m.DEFAULT_BRAND["accent"] and b["bg"] == m.DEFAULT_BRAND["bg"], "odd brand values are ignored")
c(m.read_brand(t + "/nowhere")["name"] == "AouateOS", "no brand -> default")
c(m.compute_scale(1920, 1200, 217) >= 1.5 and m.compute_scale(1920, 1080, 527) == 1.0 and m.compute_scale(1920, 1200, 0) == 1.0, "tablet scaled up, desktop monitor not")
k, x, y = m.cover_rect(1920, 1080, 1920, 1200)
c(abs(1080 * k - 1200) < 0.01 and y == 0 and x <= 0, "a 16:10 screen is covered from the top, sides trimmed")
k, x, y = m.cover_rect(1920, 1080, 1200, 1920)
c(abs(1080 * k - 1920) < 0.01 and y == 0 and x < 0, "a portrait screen is covered too")
c(m.cover_rect(0, 0, 100, 100) == (1.0, 0.0, 0.0), "a broken picture size does not divide by zero")
c(m.compute_scale(1280, 720, 100) <= 720 / 700.0 + 0.25, "scale never pushes the PIN pad off a short screen")
css = m.make_css(m.read_brand(t + "/nowhere"), 2.25, "/x/login.png").decode()
c("$" not in css and "font-size: 34px" in css and "#4da3ff" in css and "url(" not in css, "css filled in")
c("background-image: none" in m.make_css(m.DEFAULT_BRAND, 1.0).decode() or "none;" in m.make_css(m.DEFAULT_BRAND, 1.0).decode(), "css without picture")
print("BAD: " + ", ".join(a) if a else "fine")
PYEND
)
[ "$out" = fine ] && ok "greeter logic" || no "logic: $out"
# wrapper: a greeter that dies at once -> the old login screen runs
cat > "$T/fb" <<'STUB'
#!/bin/sh
echo FALLBACK-RAN
STUB
chmod +x "$T/fb"
printf '#!/bin/sh\nexit 1\n' > "$T/crash"
printf '#!/bin/sh\ntouch "$AOUATEOS_GREETER_READY"; sleep 1; exit 0\n' > "$T/good"
printf '#!/bin/sh\nsleep 30\n' > "$T/hang"
chmod +x "$T/crash" "$T/good" "$T/hang"
run() { AOUATEOS_GREETER_PY=/bin/sh AOUATEOS_GREETER_BIN=$1 AOUATEOS_GREETER_WAIT=${2:-3} AOUATEOS_GREETER_FALLBACKS=$T/fb sh "$G/greeter-wrap" 2>&1; }
run "$T/crash" | grep -q FALLBACK-RAN && ok "a crashing greeter falls back" || no "crash fallback"
run "$T/good" | grep -q FALLBACK-RAN && no "fell back although the greeter was fine" || ok "a working greeter is left alone"
run "$T/hang" 2 | grep -q FALLBACK-RAN && ok "a greeter that never shows a window falls back" || no "hang fallback"
# rotation helper: started with the login screen, stopped when it ends
printf '#!/bin/sh\necho $$ > "$ROTPID"; exec sleep 60\n' > "$T/rot"; chmod +x "$T/rot"
rm -f "$T/rotpid"; ROTPID=$T/rotpid AOUATEOS_GREETER_ROTATE=$T/rot run "$T/good" >/dev/null
sleep 0.5; rp=$(cat "$T/rotpid" 2>/dev/null)
st=$(ps -o stat= -p "${rp:-0}" 2>/dev/null | cut -c1); [ -n "$rp" ] && { [ -z "$st" ] || [ "$st" = Z ]; } && ok "the rotation helper runs with the login screen and stops with it" || no "rotation helper left running ($rp)"
[ -f "$ROOT/packaging/aouateos-desktop/usr/share/xgreeters/aouateos-greeter.desktop" ] && grep -q "^Exec=/usr/lib/aouateos/greeter/greeter-wrap" "$ROOT/packaging/aouateos-desktop/usr/share/xgreeters/aouateos-greeter.desktop" && ok "greeter registered with LightDM" || no "xgreeters file"
# rescue: a failed LightDM with the PIN screen on switches it off and leaves a note
mkdir -p "$T/l"; echo x > "$T/l/45.conf"
AOUATEOS_LIGHTDM_CONF=$T/l/45.conf AOUATEOS_GREETER_RESCUED=$T/rescued AOUATEOS_NO_SYSTEMCTL=1 sh "$G/rescue.sh"
[ ! -e "$T/l/45.conf" ] && [ -s "$T/rescued" ] && ok "rescue switches the PIN screen off after a failure" || no "rescue"
rm -f "$T/rescued"; AOUATEOS_LIGHTDM_CONF=$T/l/45.conf AOUATEOS_GREETER_RESCUED=$T/rescued AOUATEOS_NO_SYSTEMCTL=1 sh "$G/rescue.sh"
[ ! -e "$T/rescued" ] && ok "rescue does nothing when the PIN screen is off" || no "rescue ran needlessly"
grep -q "OnFailure=aouateos-greeter-rescue.service" "$ROOT/packaging/aouateos-desktop/usr/lib/systemd/system/lightdm.service.d/50-aouateos-rescue.conf" && ok "LightDM failure triggers the rescue" || no "OnFailure drop-in"
exit $fail
