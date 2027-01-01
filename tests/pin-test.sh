#!/usr/bin/env bash
# aouateos-pin: logic self-test, plus the real path PAM takes (pam_exec helper -> socket -> checker).
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-pin
fail=0; ok() { echo "  PASS  $1"; }; no() { echo "  FAIL  $1"; fail=1; }
out=$(python3 "$S" --selftest 2>&1) && ok "pin self-test" || no "self-test: $out"
T=$(mktemp -d); trap 'kill $srv 2>/dev/null; rm -rf "$T"' EXIT
export AOUATEOS_PIN_DIR=$T/pin AOUATEOS_PIN_SOCK=$T/s.sock
me=$(id -un)
python3 - "$S" "$me" <<'PYEND'
import importlib.machinery, importlib.util, sys
loader = importlib.machinery.SourceFileLoader("pin", sys.argv[1]); spec = importlib.util.spec_from_loader("pin", loader)
m = importlib.util.module_from_spec(spec); loader.exec_module(m); m.ensure_dir(); m.set_pin(sys.argv[2], "4815")
PYEND
# a tiny stand-in for systemd's socket activation: each connection becomes stdin of "serve"
python3 - "$S" <<'PYEND' &
import os, socket, subprocess, sys
srv = socket.socket(socket.AF_UNIX); srv.bind(os.environ["AOUATEOS_PIN_SOCK"]); srv.listen(8)
while True:
    c, _ = srv.accept()
    subprocess.run([sys.executable, sys.argv[1], "serve"], stdin=c, check=False)
    c.close()
PYEND
srv=$!
for _ in $(seq 1 50); do [ -S "$T/s.sock" ] && break; sleep 0.1; done
pamrun() { printf '%s\0' "$2" | PAM_TYPE=auth PAM_USER="$1" python3 "$S" pam; }
pamrun "$me" 4815 && ok "right PIN accepted through the socket" || no "right PIN refused"
pamrun "$me" 1111 && no "wrong PIN accepted" || ok "wrong PIN refused"
pamrun "$me" "not-a-pin-password" && no "password accepted as PIN" || ok "a normal password falls through"
pamrun nobody 4815 && no "someone else's PIN accepted" || ok "no PIN for another user"
for _ in 1 2 3 4 5; do pamrun "$me" 0000 >/dev/null; done
pamrun "$me" 4815 && no "accepted while locked" || ok "locked after five wrong tries"
# the window hands the PIN over on stdin (as root in CI; AOUATEOS_* keep it in the temp dir)
export AOUATEOS_PAM_DIR=$T/pam; mkdir -p "$T/pam"
if [ "$(id -u)" = 0 ]; then
    echo 1234 | python3 "$S" set-stdin nobody >/dev/null 2>&1 && no "weak PIN accepted from the window" || ok "window path refuses a weak PIN"
    echo 90817 | python3 "$S" set-stdin nobody >/dev/null 2>&1 && ok "window path sets a PIN" || no "window path failed"
fi
[ -f packaging/aouateos-base/usr/share/applications/aouateos-pin.desktop ] || [ -f "$ROOT/packaging/aouateos-base/usr/share/applications/aouateos-pin.desktop" ] && ok "menu entry exists" || no "menu entry"
exit $fail
