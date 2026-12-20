#!/bin/bash
# Plex Media Server from Plex's official apt repo (repo.plex.tv, v2 key).
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh

KEYRING=/etc/apt/keyrings/plexmediaserver.v2.gpg
LIST=/etc/apt/sources.list.d/plex.list

defer_if_offline
wait_online

install -d -m 0755 /etc/apt/keyrings
if [ ! -s "$KEYRING" ]; then
    tmp=$(mktemp)
    retry 5 curl -fsSL -o "$tmp" https://downloads.plex.tv/plex-keys/PlexSign.v2.key
    gpg --batch --yes --dearmor -o "$KEYRING" "$tmp"
    rm -f "$tmp"
    chmod 0644 "$KEYRING"
fi
echo "deb [arch=amd64 signed-by=$KEYRING] https://repo.plex.tv/deb/ public main" > "$LIST"

retry 3 apt-get update
export DEBIAN_FRONTEND=noninteractive
retry 3 apt-get install -y --no-install-recommends plexmediaserver

# Shared library group + GPU device groups for hardware transcoding.
for g in media render video; do
    getent group "$g" >/dev/null && usermod -aG "$g" plex
done

systemctl enable plexmediaserver.service
systemctl restart plexmediaserver.service   # restart so new groups apply
aouateos-firewall enable plex
log "Plex installed: http://$(primary_ipv4):32400/web"
