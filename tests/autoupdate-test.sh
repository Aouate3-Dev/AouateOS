#!/usr/bin/env bash
# aouateos-autoupdate against local git repos, a real GPG key and a stub updater.
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
# Needs root (apply paths refuse otherwise) and openssl.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-autoupdate
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/lib" "$T/state" "$T/ps/AC"
sed "s#/usr/lib/aouateos/lib.sh#$T/lib/lib.sh#" "$S" > "$T/au"; chmod +x "$T/au"
cat > "$T/lib/lib.sh" <<'L'
AOUATEOS_STATE=/nonexistent
log() { echo "log: $*"; }
retry() { shift; "$@"; }
wait_online() { return 0; }
apt_install() { return 0; }
L
command -v openssl >/dev/null || { echo "autoupdate: skipped (no openssl)"; exit 0; }
git() { command git -c user.name=t -c user.email=t@t -c init.defaultBranch=main "$@"; }
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }

# signing key (the "AouateOS update key") and a different key, to prove other signers are refused
openssl genrsa -out "$T/priv.pem" 2048 2>/dev/null
openssl rsa -in "$T/priv.pem" -pubout -out "$T/key.pem" 2>/dev/null
openssl genrsa -out "$T/evil.pem" 2048 2>/dev/null

# fake source repo with a stub updater that records how it was called
mkdir -p "$T/src/updater" && cd "$T/src" && git init -q
cat > updater/update.sh <<U
#!/bin/bash
echo "ran \$* tarball=\${AOUATEOS_UPDATE_TARBALL:+yes}" >> "$T/ran"
U
echo v1 > f; git add -A; git commit -q -m c1; C1=$(git rev-parse HEAD)
# updates repo
mkdir -p "$T/upd/channels" && cd "$T/upd" && git init -q
publish() { # serial commit [private key]
    printf 'version=0.2.0\ncommit=%s\nserial=%s\n' "$2" "$1" > channels/stable
    openssl dgst -sha256 -sign "${3:-$T/priv.pem}" -out channels/stable.sig channels/stable
    git add -A; git commit -q -m "release $1"
}
publish 1 "$C1"
cd "$ROOT" || exit 1
export AOUATEOS_AU_CONF=$T/conf AOUATEOS_AU_STATE=$T/state AOUATEOS_AU_KEY=$T/nokey.pem \
       AOUATEOS_SOURCE_URL=$T/src AOUATEOS_UPDATES_URL=$T/upd AOUATEOS_AU_POWER=$T/ps
echo 1 > "$T/ps/AC/online"; echo Mains > "$T/ps/AC/type"

chk "shipped update key is a valid RSA public key" 'openssl pkey -pubin -in "$ROOT/packaging/aouateos-base/etc/aouateos/update-key.pem" -noout -text 2>/dev/null | grep -q "Public-Key: (4096 bit)"'
chk "default channel is off" '[ "$("$T/au" channel)" = off ]'
chk "stable refused without a key" '! "$T/au" channel stable >/dev/null 2>&1'
export AOUATEOS_AU_KEY=$T/key.pem
if [ "$(id -u)" = 0 ]; then
    chk "stable accepted with key" '"$T/au" channel stable >/dev/null'
    out=$("$T/au" check 2>&1); chk "check sees release" '[[ $out == *"update available: 0.2.0 ${C1:0:12}"* ]]'
    # tampered pointer: change the commit but keep the old signature
    ( cd "$T/upd" && sed -i 's/^commit=.*/commit=0000000000000000000000000000000000000000/' channels/stable && git commit -qam tamper )
    out=$("$T/au" check 2>&1); chk "tampered pointer refused" '[[ $out == *"NOT valid"* ]]'
    ( cd "$T/upd" && git reset -q --hard HEAD~1 )
    # signed by someone else
    ( cd "$T/upd" && publish 2 "$C1" "$T/evil.pem" )
    out=$("$T/au" check 2>&1); chk "other signer refused" '[[ $out == *"NOT valid"* ]]'
    ( cd "$T/upd" && git reset -q --hard HEAD~1 )
    # apply
    : > "$T/ran"
    "$T/au" now >"$T/out" 2>&1; chk "now succeeds" '[ $? -eq 0 ] || grep -q installed "$T/out"'
    chk "updater ran with the pinned commit" 'grep -q "ran --ref ${C1:0:12} tarball=yes" "$T/ran"'
    chk "state recorded" '[ "$(cat "$T/state/last-commit")" = "$C1" ] && [ "$(cat "$T/state/serial")" = 1 ]'
    out=$("$T/au" check 2>&1); chk "then up to date" '[[ $out == *"up to date"* ]]'
    # downgrade: installed serial is higher than the pointer
    echo 5 > "$T/state/serial"
    out=$("$T/au" check 2>&1); chk "older pointer refused" '[[ $out == *"downgrade"* ]]'
    echo 1 > "$T/state/serial"
    # main channel follows the branch tip
    ( cd "$T/src" && echo v2 > f && git commit -qam c2 ); C2=$(git -C "$T/src" rev-parse HEAD)
    "$T/au" channel main >/dev/null
    out=$("$T/au" check 2>&1); chk "main sees new commit" '[[ $out == *"${C2:0:12}"* ]]'
    # nightly run skips on battery, runs on AC
    rm "$T/ps/AC/online"; mkdir -p "$T/ps/BAT0"; echo Battery > "$T/ps/BAT0/type"; echo 0 > "$T/ps/AC/online"
    : > "$T/ran"; "$T/au" run >/dev/null 2>&1; chk "skips on battery" '[ ! -s "$T/ran" ]'
    echo 1 > "$T/ps/AC/online"
    "$T/au" run >/dev/null 2>&1; chk "runs on AC" 'grep -q "ran --ref ${C2:0:12}" "$T/ran"'
    "$T/au" channel off >/dev/null; : > "$T/ran"; "$T/au" run >/dev/null 2>&1
    chk "off does nothing" '[ ! -s "$T/ran" ]'
fi
[ $fail = 0 ] && echo "autoupdate: ok"
exit $fail
