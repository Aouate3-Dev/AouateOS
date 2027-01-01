#!/bin/bash
# The update notifier's decisions and its --check-once mode against a stub aouateos-autoupdate.
set -u
cd "$(dirname "$0")/.." || exit 1
TRAY=packaging/aouateos-desktop/usr/bin/aouateos-update-tray
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }

out=$(python3 "$TRAY" --selftest 2>&1) && ok "decision logic" || no "decision logic: $out"

stub() { printf '#!/bin/sh\n%s\n' "$1" > "$T/au"; chmod +x "$T/au"; }
run() { AOUATEOS_UPDATE_BIN="$T/none" AOUATEOS_AUTOUPDATE_BIN="$T/au" HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" python3 "$TRAY" --check-once 2>&1; }

stub 'echo "update available: 0.2.0 0123456789abcdef"'
out=$(run); [ "$out" = "available 0.2.0 0123456789ab " ] && ok "update found" || no "update found: $out"
stub 'echo "up to date (main 0123456789ab)"'
out=$(run); case "$out" in "current main 0123456789ab"*) ok "up to date" ;; *) no "up to date: $out" ;; esac
stub 'echo "channel is off"'
out=$(run); case "$out" in off*) ok "channel off" ;; *) no "channel off: $out" ;; esac
stub 'echo "couldn'"'"'t reach the update channel (offline?)" >&2; exit 1'
out=$(run)
case "$out" in error*"offline"*) ok "offline is reported as an error" ;; *) no "offline: $out" ;; esac
AOUATEOS_AUTOUPDATE_BIN="$T/au" python3 "$TRAY" --check-once >/dev/null 2>&1 && no "error exit status" || ok "error exit status"
AOUATEOS_AUTOUPDATE_BIN="$T/missing" python3 "$TRAY" --check-once >/dev/null 2>&1 && no "missing tool" || ok "missing tool is an error, not a crash"

# waiting Debian updates are reported on a second line, when the tool answers
printf '#!/bin/sh\necho "pending=7 security=2 digest=0123456789ab"\n' > "$T/sys"; chmod +x "$T/sys"
stub 'echo "up to date (main 0123456789ab)"'
out=$(AOUATEOS_UPDATE_BIN="$T/sys" AOUATEOS_AUTOUPDATE_BIN="$T/au" HOME="$T/home" XDG_CONFIG_HOME="$T/home/.config" python3 "$TRAY" --check-once 2>&1)
case "$out" in *"system 7 2"*) ok "system updates reported" ;; *) no "system updates: $out" ;; esac
S=packaging/aouateos-base/usr/sbin
[ -x $S/aouateos-update-all ] && bash $S/aouateos-update-all --bogus >/dev/null 2>&1; [ $? -eq 2 ] || [ "$(id -u)" -ne 0 ] && ok "update-all refuses bad input" || no "update-all"
[ -f packaging/aouateos-desktop/etc/xdg/autostart/aouateos-update-tray.desktop ] && grep -q '^Exec=/usr/bin/aouateos-update-tray' packaging/aouateos-desktop/etc/xdg/autostart/aouateos-update-tray.desktop && ok "starts at login" || no "autostart entry"
exit "$fail"
