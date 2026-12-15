#!/usr/bin/env bash
# aouateos-ipoverlay: on/off bookkeeping and the address parsing (no window is opened).
# shellcheck disable=SC2034  # read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-desktop/usr/bin/aouateos-ipoverlay
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AOUATEOS_IPO_CONF=$T/conf AOUATEOS_IPO_PID=$T/pid AOUATEOS_IPO_NOSPAWN=1
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
chk "off by default" '[ "$(python3 -I "$S" status)" = off ]'
python3 -I "$S" on >/dev/null
chk "on is remembered" '[ "$(python3 -I "$S" status)" = on ]'
python3 -I "$S" toggle >/dev/null
chk "toggle turns it off" '[ "$(python3 -I "$S" status)" = off ]'
chk "bad argument fails" '! python3 -I "$S" bogus >/dev/null 2>&1'
out=$(python3 -I - "$S" <<'PY'
import importlib.machinery, importlib.util, sys
l = importlib.machinery.SourceFileLoader("m", sys.argv[1]); s = importlib.util.spec_from_loader("m", l)
m = importlib.util.module_from_spec(s); l.exec_module(m)
print(m.parse_route_src("1.1.1.1 via 10.0.0.1 dev eth0 src 10.0.0.5 uid 0"))
print(m.parse_first_global("2: eth0    inet 192.168.1.20/24 brd 192.168.1.255 scope global eth0"))
print(repr(m.parse_route_src("")))
PY
)
chk "route parsing" '[ "$out" = "$(printf "10.0.0.5\n192.168.1.20\n%s" "\"\"" | sed "s/\"\"/\x27\x27/")" ]'
exit $fail
