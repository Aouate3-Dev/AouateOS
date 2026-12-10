#!/bin/bash
# Starter media library on the boot disk, shared over SMB to the "media"
# group. Phase 3 (pools) moves it onto a data pool.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/brenduhos/lib.sh

SHARES=/etc/samba/brenduhos-shares.conf

install -d -m 2775 -o root -g media /srv/media
for d in movies tv music; do
    install -d -m 2775 -o root -g media "/srv/media/$d"
done

if ! grep -q '^\[media\]' "$SHARES"; then
    cat >> "$SHARES" <<'SHARE'

[media]
   comment = Media library (Plex)
   path = /srv/media
   valid users = @media @admins
   force group = media
   create mask = 0664
   directory mask = 2775
   read only = no
SHARE
fi

testparm -s >/dev/null 2>&1 || { log "smb.conf failed testparm"; exit 1; }
systemctl reload-or-restart smbd.service
log "media share ready at /srv/media"
