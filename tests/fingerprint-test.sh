#!/usr/bin/env bash
# aouateos-fingerprint with stub tools: device detection and install order.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-fingerprint
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/lib"
# lib.sh stand-in so the script runs outside an installed system
sed "s#/usr/lib/aouateos/lib.sh#$T/lib/lib.sh#" "$S" > "$T/fp"; chmod +x "$T/fp"
cat > "$T/lib/lib.sh" <<'L'
AOUATEOS_STATE=/nonexistent
log() { echo "log: $*"; }
retry() { shift; "$@"; }
wait_online() { return 0; }
apt_install() { echo "apt_install $*" >> "$CALLS"; }
L
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
export CALLS=$T/calls AOUATEOS_FP_DIR=$T/work PATH=$T/bin:$PATH
stub() { printf '#!/bin/sh\necho "%s $*" >> "%s"\n%s\n' "$1" "$CALLS" "${2:-exit 0}" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
# no reader
printf '#!/bin/sh\nexit 1\n' > "$T/bin/lsusb"; chmod +x "$T/bin/lsusb"
chk "status without reader" 'out=$("$T/fp" status); [[ $out == *"none supported"* ]]'
chk "install refuses without reader" '! "$T/fp" install 2>/dev/null'
# a reader, with every tool stubbed
printf '#!/bin/sh\n[ "$2" = 138a:0097 ]\n' > "$T/bin/lsusb"; chmod +x "$T/bin/lsusb"
stub git 'if [ "$1" = clone ]; then for a; do d=$a; done; mkdir -p "$d/debian"; else echo abc1234; fi'
stub mk-build-deps; stub dpkg-buildpackage 'touch ../x.deb'
stub apt-get; stub validity-sensors-firmware; stub systemctl 'case "$1" in is-active) exit 0;; esac'
stub id 'echo 0'
chk "status finds reader" 'out=$("$T/fp" status); [[ $out == *"found (138a:0097)"* ]]'
if [ "$(id -u)" -eq 0 ]; then
    : > "$CALLS"
    "$T/fp" install >"$T/out" 2>&1 || { echo "FAIL install ran"; cat "$T/out"; fail=1; }
    chk "builds all three" '[ "$(grep -c "^dpkg-buildpackage" "$CALLS")" = 3 ]'
    chk "installs built debs" 'grep -q "^apt-get install" "$CALLS"'
    chk "fetches firmware" 'grep -q "^validity-sensors-firmware" "$CALLS"'
    chk "enables services" 'grep -q "enable --now python3-validity" "$CALLS"'
    chk "python-validity comes from GitHub" 'grep -q "^git clone .* https://github.com/uunicorn/python-validity.git" "$CALLS"'
    chk "open-fprintd comes from GitHub" 'grep -q "^git clone .* https://github.com/uunicorn/open-fprintd.git" "$CALLS"'
    chk "fprintd-clients comes from GitLab" 'grep -q "^git clone .*--branch debian/clients-only https://gitlab.freedesktop.org/uunicorn/fprintd.git" "$CALLS"'
    chk "reset needs --yes" '! "$T/fp" reset 2>/dev/null'
fi
[ $fail = 0 ] && echo "fingerprint tool: ok"
exit $fail
