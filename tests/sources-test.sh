#!/usr/bin/env bash
# aouateos-sources against a temporary apt directory with a stub apt-get.
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-sources
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/apt/sources.list.d" "$T/bin"
cat > "$T/apt/sources.list.d/debian.sources" <<'SRC'
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie trixie-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp

Types: deb
URIs: http://security.debian.org/debian-security
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp
SRC
printf 'Types: deb\nURIs: https://pkgs.tailscale.com/stable/debian\nSuites: trixie\nComponents: main\nSigned-By: /usr/share/keyrings/tailscale.gpg\n' > "$T/apt/sources.list.d/tailscale.sources"
printf 'deb [signed-by=/usr/share/keyrings/x.gpg] https://pkg.example.org/apt any main\n' > "$T/apt/sources.list.d/example.list"
export AOUATEOS_APT_DIR=$T/apt AOUATEOS_SOURCES_BACKUPS=$T/backups AOUATEOS_SOURCES_NOUPDATE=1
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
D=$T/apt/sources.list.d/debian.sources
out=$("$S" status)
chk "status reads the Debian sources" '[[ $out == *"format=deb822"* && $out == *"components=main contrib non-free non-free-firmware"* && $out == *"mirror=http://deb.debian.org/debian"* ]]'
chk "third-party sources listed" '[[ $out == *"source=tailscale.sources|yes|https://pkgs.tailscale.com/stable/debian"* && $out == *"source=example.list|yes|https://pkg.example.org/apt"* ]]'
"$S" component non-free off >/dev/null
chk "component off in both stanzas" '! grep -q "non-free " "$D" && [ "$(grep -c "^Components: main contrib non-free-firmware$" "$D")" = 2 ]'
"$S" component non-free on >/dev/null
chk "component on again" '[ "$(grep -c "non-free" "$D")" = 4 ] || grep -q "^Components: main contrib non-free-firmware non-free$" "$D"'
chk "main cannot be removed" '! "$S" component main off 2>/dev/null'
"$S" mirror https://mirror.example.org/debian/ >/dev/null
chk "mirror changes the main stanza only" 'grep -q "^URIs: https://mirror.example.org/debian$" "$D" && grep -q "^URIs: http://security.debian.org/debian-security$" "$D"'
for bad in "file:///tmp/x" "http://a b/debian" 'http://x/$(id)' "ftp://x/debian" "http://x;y/"; do
    chk "bad mirror $bad rejected" '! "$S" mirror "$bad" 2>/dev/null'
done
"$S" mirror default >/dev/null
chk "mirror default" 'grep -q "^URIs: https://deb.debian.org/debian$" "$D"'
"$S" backports on >/dev/null
BP=$T/apt/sources.list.d/aouateos-backports.sources
chk "backports file created with the same key" 'grep -q "^Suites: trixie-backports" "$BP" && grep -q "^Signed-By: /usr/share/keyrings/debian-archive-keyring.pgp" "$BP"'
"$S" backports off >/dev/null
chk "backports off" 'grep -q "^Enabled: no" "$BP" && [[ $("$S" status) == *"backports=off"* ]]'
"$S" source tailscale.sources off >/dev/null
chk "deb822 source disabled" 'grep -q "^Enabled: no" "$T/apt/sources.list.d/tailscale.sources" && [[ $("$S" status) == *"source=tailscale.sources|no|"* ]]'
"$S" source tailscale.sources on >/dev/null
chk "deb822 source enabled" '[[ $("$S" status) == *"source=tailscale.sources|yes|"* ]]'
"$S" source example.list off >/dev/null
chk "one-line source disabled" '! grep -q "^deb " "$T/apt/sources.list.d/example.list" && [[ $("$S" status) == *"source=example.list|no|"* ]]'
"$S" source example.list on >/dev/null
chk "one-line source restored exactly" 'grep -q "^deb \[signed-by=/usr/share/keyrings/x.gpg\] https://pkg.example.org/apt any main$" "$T/apt/sources.list.d/example.list"'
chk "debian sources protected from source" '! "$S" source debian.sources off 2>/dev/null && ! "$S" source ../x.list off 2>/dev/null'
chk "convert refused when already modern" '! "$S" convert 2>/dev/null'
# A change that apt rejects is undone.
printf '#!/bin/sh\nexit 100\n' > "$T/bin/apt-get"; chmod +x "$T/bin/apt-get"
unset AOUATEOS_SOURCES_NOUPDATE
before=$(cat "$D")
PATH=$T/bin:$PATH "$S" component contrib off >/dev/null 2>&1
rc=$?
chk "failed apt update rolls back" '[ "$rc" != 0 ] && [ "$(cat "$D")" = "$before" ]'
chk "a backup was kept" '[ -n "$(ls "$T/backups")" ]'
[ "$fail" = 0 ] && echo "sources ok"; exit "$fail"
