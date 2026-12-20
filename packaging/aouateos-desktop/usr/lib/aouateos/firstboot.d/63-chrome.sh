#!/bin/bash
# Google Chrome on desktop installs. It is not in Debian, so it comes from
# Google's own package; that package adds Google's apt repo, so Chrome then
# updates with the rest of the system. Firefox stays the default browser.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

[ "$DESKTOP" != none ] || exit 0
[ "$(dpkg --print-architecture)" = amd64 ] || { log "Chrome is amd64 only; skipping"; exit 0; }
if dpkg -s google-chrome-stable >/dev/null 2>&1; then
    log "Chrome already installed"; exit 0
fi

defer_if_offline
wait_online
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
deb="$tmp/google-chrome-stable.deb"
retry 3 curl -fsSL --max-time 300 -o "$deb" \
    https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb
dpkg-deb --field "$deb" Package | grep -qx google-chrome-stable \
    || { log "download wasn't the Chrome package"; exit 1; }
chmod 755 "$tmp"; chmod 644 "$deb"
apt_install "$deb"
log "Google Chrome installed (Firefox is still the default browser)"
