#!/usr/bin/env bash
# aouateos-users against fake passwd/group files and stub account tools.
# Needs root (the helper refuses otherwise). Prints one line per failure.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
H=$ROOT/packaging/aouateos-desktop/usr/sbin/aouateos-users
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin"
for c in useradd usermod userdel gpasswd chpasswd pdbedit; do
    printf '#!/bin/sh\necho "%s $*" >> "%s/calls"\nexit 0\n' "$c" "$T" > "$T/bin/$c"
    chmod +x "$T/bin/$c"
done
printf '#!/bin/sh\nexit 1\n' > "$T/bin/pgrep"; chmod +x "$T/bin/pgrep"
cat > "$T/passwd" <<'EOF'
root:x:0:0:root:/root:/bin/bash
daemon:x:1:1:daemon:/usr/sbin:/usr/sbin/nologin
chris:x:1000:1000:Chris Aouate,,,:/home/chris:/bin/bash
sam:x:1001:1001:Sam Guest:/home/sam:/bin/bash
nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin
EOF
cat > "$T/group" <<'EOF'
root:x:0:
sudo:x:27:chris
admins:x:990:chris
audio:x:29:
video:x:44:
media:x:991:
users:x:100:
EOF
export AOUATEOS_PASSWD=$T/passwd AOUATEOS_GROUP=$T/group PATH=$T/bin:$PATH PKEXEC_UID=1000
fail=0
ok()  { :; }
bad() { echo "FAIL: $1"; fail=1; }
run() { "$H" "$@"; }
expect_fail() { local what=$1; shift; if "$@" >/dev/null 2>&1 </dev/null; then bad "$what"; fi; }

[ "$(run list | sed -n 1p)" = "chris|1000|Chris Aouate|1|/home/chris" ] || bad "list admin row"
[ "$(run list | sed -n 2p)" = "sam|1001|Sam Guest|0|/home/sam" ] || bad "list normal row"
[ "$(run list | wc -l)" -eq 2 ] || bad "list skips system accounts"

expect_fail "bad name (uppercase)" run add Bob
expect_fail "bad name (leading digit)" run add 1bob
expect_fail "bad name (dot)" run add 'a.b'
expect_fail "existing name" run add sam
expect_fail "short password" bash -c "printf 'Full\nshort\n' | '$H' add bob"
expect_fail "colon in full name" bash -c "printf 'Bo:b\nlongenough1\n' | '$H' add bob"
expect_fail "passwd for root" bash -c "echo longenough1 | '$H' passwd root"
expect_fail "passwd for system user" bash -c "echo longenough1 | '$H' passwd daemon"
expect_fail "demote yourself" run admin chris off
expect_fail "delete yourself" run delete chris keep
expect_fail "delete root" run delete root keep
expect_fail "bad delete mode" run delete sam purge

: > "$T/calls"
printf 'Bob Builder\nlongenough1\n' | run add bob admin >/dev/null || bad "add succeeds"
grep -q '^useradd -m -s /bin/bash -c Bob Builder -G audio,video,media,sudo,admins -- bob' "$T/calls" || bad "add groups: $(cat "$T/calls")"
grep -q '^chpasswd' "$T/calls" || bad "add sets password"
: > "$T/calls"
echo longenough1 | run passwd sam >/dev/null || bad "passwd ok"
grep -q '^chpasswd' "$T/calls" || bad "passwd calls chpasswd"
: > "$T/calls"
run admin sam on >/dev/null || bad "admin on"
grep -q '^usermod -aG sudo,admins -- sam' "$T/calls" || bad "admin on groups"
: > "$T/calls"
run delete sam remove >/dev/null || bad "delete remove"
grep -q '^userdel -r -- sam' "$T/calls" || bad "delete removes home"
# Last administrator can't be removed (acting as someone else).
PKEXEC_UID=1001 expect_fail "demote last admin" run admin chris off
PKEXEC_UID=1001 expect_fail "delete last admin" run delete chris keep
[ "$fail" = 0 ] && echo "users helper: ok"
exit "$fail"
