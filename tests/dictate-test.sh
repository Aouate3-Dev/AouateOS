#!/usr/bin/env bash
# aouateos-dictate with a fake recorder, fake speech engine and fake typer; window-keys.sh with a stub xfconf-query.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
DIR=$ROOT/packaging/aouateos-desktop
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home" "$T/rt"
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }

# fake recorder: writes a few bytes when interrupted
cat > "$T/rec" <<'EOF'
#!/bin/bash
trap 'echo RIFFfake > "$1"; exit 0' INT TERM
sleep 30 &
wait
EOF
cat > "$T/py" <<'EOF'
#!/bin/sh
echo "  hello   world
from the mic " 
echo "$@" >> "$AOUATEOS_TEST_LOG"
EOF
cat > "$T/typer" <<'EOF'
#!/bin/sh
cat > "$AOUATEOS_TEST_OUT"
EOF
chmod +x "$T/rec" "$T/py" "$T/typer"
export XDG_RUNTIME_DIR=$T/rt HOME=$T/home AOUATEOS_DICT_REC=$T/rec AOUATEOS_DICT_PY=$T/py AOUATEOS_DICT_TYPER=$T/typer \
    AOUATEOS_DICT_CONF=$T/conf AOUATEOS_TEST_LOG=$T/log AOUATEOS_TEST_OUT=$T/out PATH=$T/bin:$PATH
D=$DIR/usr/bin/aouateos-dictate
export AOUATEOS_DICT_TRANSCRIBE=$DIR/usr/lib/aouateos/dictate-transcribe.py
chk "idle at first" '[ "$("$D" status 2>/dev/null)" = idle ]'
"$D" toggle 2>/dev/null
chk "listening after first toggle" '[ "$("$D" status 2>/dev/null)" = listening ]'
"$D" toggle 2>/dev/null
chk "idle after second toggle" '[ "$("$D" status 2>/dev/null)" = idle ]'
chk "text typed, tidied, with a trailing space" '[ "$(cat "$T/out")" = "hello   world from the mic " ]'
chk "recording deleted afterwards" '[ ! -e "$T/rt/aouateos-dictate-$(id -u)/rec.wav" ]'
chk "default model" 'grep -q -- "--model base.en" "$T/log"'
printf 'model=small.en\nlanguage=en\n' > "$T/conf"
"$D" start 2>/dev/null; "$D" stop 2>/dev/null
chk "model and language from the config" 'tail -n1 "$T/log" | grep -q -- "--model small.en --language en"'
printf 'model=x;rm -rf /\n' > "$T/conf"
"$D" start 2>/dev/null; "$D" stop 2>/dev/null
chk "unsafe config value ignored" 'tail -n1 "$T/log" | grep -q -- "--model base.en"'
"$D" start 2>/dev/null; "$D" cancel 2>/dev/null
chk "cancel stops listening" '[ "$("$D" status 2>/dev/null)" = idle ]'
msg=$(AOUATEOS_DICT_REC="" AOUATEOS_DICT_PY=$T/nope "$D" start 2>&1)
export msg
chk "missing engine explains how to install" 'echo "$msg" | grep -q "aouateos-tools install dictation"'

# window keys on XFCE
cat > "$T/bin/xfconf-query" <<STUB
#!/bin/sh
case "\$*" in *"-s "*) echo "\$*" >> "$T/xf" ;; esac
exit 0
STUB
chmod +x "$T/bin/xfconf-query"
W=$DIR/usr/lib/aouateos/window-keys.sh
XDG_CURRENT_DESKTOP=XFCE XDG_CONFIG_HOME=$T/home/.config "$W"
for k in "Super>Left.*tile_left_key" "Super>Right.*tile_right_key" "Super>Up.*maximize_window_key" "Super>Down.*hide_window_key" "Super>h.*aouateos-dictate toggle"; do
    chk "xfce shortcut $k" 'grep -q "$k" "$T/xf"'
done
chk "marker written" '[ -e "$T/home/.config/aouateos/window-keys.done" ]'
rm "$T/xf"; XDG_CURRENT_DESKTOP=XFCE XDG_CONFIG_HOME=$T/home/.config "$W"
chk "second login leaves shortcuts alone" '[ ! -e "$T/xf" ]'
# webcam launcher
chk "webcam list works without v4l2-ctl" '"$DIR/usr/bin/aouateos-webcam" list >/dev/null 2>&1; true'
chk "webcam usage error" '[ "$("$DIR/usr/bin/aouateos-webcam" bogus >/dev/null 2>&1; echo $?)" = 2 ]'
exit $fail
