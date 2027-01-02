#!/bin/bash
# aouateos-screen and its service runner, with a pretend x11vnc (no display needed).
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
TOOL=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-screen
RUN=$ROOT/packaging/aouateos-base/usr/lib/aouateos/screen-run.sh
UNIT=$ROOT/packaging/aouateos-base/usr/lib/systemd/system/aouateos-screen.service
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fail=1; }

mkdir -p "$T/bin" "$T/etc" "$T/x11" "$T/run" "$T/novnc"
cat > "$T/bin/x11vnc" <<'EOF'
#!/bin/sh
if [ "$1" = "-help" ]; then echo "  -unixsock str"; [ -z "${NO_ONLY:-}" ] && echo "   x11vnc -unixsock ~/s/mysock -rfbport 0 ..."; exit 0; fi
echo "$@" > "$ARGS_OUT"
EOF
chmod +x "$T/bin/x11vnc"
export ARGS_OUT=$T/args AOUATEOS_X11VNC=$T/bin/x11vnc AOUATEOS_SCREEN_SOCK=$T/run/s/screen.sock AOUATEOS_X11_DIR=$T/x11 AOUATEOS_FB=$T/fb0
touch "$T/x11/X1" "$T/x11/X0" "$T/fb0"

# service runner: desktop
AOUATEOS_SCREEN_MODE=x sh "$RUN" 2>"$T/err"
a=$(cat "$ARGS_OUT" 2>/dev/null)
case "$a" in *"-display :0 "*) ok "shares the lowest display (:0)";; *) no "display: $a";; esac
case "$a" in *"-auth guess"*) ok "finds the login screen's or the user's X authority";; *) no "auth: $a";; esac
case "$a" in *"-unixsock $T/run/s/screen.sock -rfbport 0 "*) ok "private socket, TCP port 0 (none)";; *) no "socket: $a";; esac
case "$a" in *"-nopw"*) ok "no VNC password (the socket is root-only)";; *) no "nopw";; esac
[ "$(stat -c %a "$T/run/s")" = 700 ] && ok "socket folder is private (umask 077)" || no "folder mode $(stat -c %a "$T/run/s")"
case "$a" in *"-rfbport 5"*|*"-rfbport 1"*) no "must not pick a TCP port: $a";; *) ok "no TCP port chosen";; esac

# service runner: no desktop -> text console
rm -f "$ARGS_OUT"
AOUATEOS_SCREEN_MODE=console sh "$RUN" 2>/dev/null
a=$(cat "$ARGS_OUT" 2>/dev/null)
case "$a" in *"-rawfb console"*"-pipeinput UINPUT"*"-unixsock "*"-rfbport 0"*) ok "headless machine shares the text console";; *) no "console: $a";; esac

# refuses when this x11vnc can't do socket-only
rm -f "$ARGS_OUT"
NO_ONLY=1 AOUATEOS_SCREEN_MODE=x sh "$RUN" 2>"$T/err"; rc=$?
[ "$rc" = 78 ] && [ ! -e "$ARGS_OUT" ] && ok "refuses (and doesn't retry) when it can't avoid a network port" || no "refusal rc=$rc"
AOUATEOS_X11VNC=$T/bin/none AOUATEOS_SCREEN_MODE=x sh "$RUN" 2>/dev/null; [ "$?" = 78 ] && ok "missing x11vnc is a clear, final error" || no "missing x11vnc"

# unit
grep -q '^ConditionPathExists=/etc/aouateos/screen-enabled' "$UNIT" && ok "unit only runs when turned on" || no "unit condition"
grep -q '^RestartPreventExitStatus=78' "$UNIT" && grep -q '^UMask=0077' "$UNIT" && grep -q '^RuntimeDirectoryMode=0700' "$UNIT" && ok "unit keeps the socket private" || no "unit hardening"
grep -q '^PrivateNetwork=yes' "$UNIT" && ok "unit has no network of its own (x11vnc's stray TCP port stays unreachable)" || no "unit PrivateNetwork"

# command
export AOUATEOS_SCREEN_ETC=$T/etc AOUATEOS_SCREEN_NOSYSTEMD=1 AOUATEOS_SCREEN_NOVNC=$T/novnc
export PATH=$T/bin:$PATH
j=$(python3 "$TOOL" status --json)
python3 -c "import json,sys; d=json.loads(sys.argv[1]); assert d['enabled'] is False and d['server'] is True and d['viewer'] is True" "$j" && ok "status (off)" || no "status off: $j"
python3 "$TOOL" on >/dev/null 2>&1 && [ -e "$T/etc/screen-enabled" ] && ok "on writes the switch" || no "on"
python3 "$TOOL" status | grep -q "waiting for a screen" && ok "on, nothing shared yet" || no "status waiting"
mkdir -p "$T/run/s"; touch "$T/run/s/screen.sock"; AOUATEOS_SCREEN_SOCK=$T/run/s/screen.sock python3 "$TOOL" status | grep -q "sharing the screen" && ok "status when sharing" || no "status sharing"
python3 "$TOOL" off >/dev/null 2>&1 && [ ! -e "$T/etc/screen-enabled" ] && ok "off removes the switch" || no "off"
PATH=$T/nobin /usr/bin/python3 "$TOOL" on 2>"$T/err"; rc=$?
[ "$rc" = 1 ] && grep -q "x11vnc" "$T/err" && [ ! -e "$T/etc/screen-enabled" ] && ok "on without x11vnc says what to install" || no "on w/o x11vnc rc=$rc"
[ "$fail" = 0 ] && echo "screen: all good"
exit $fail
