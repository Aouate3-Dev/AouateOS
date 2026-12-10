#!/bin/bash
# Remote desktop: xrdp, so Windows "Remote Desktop Connection", the
# Microsoft Remote Desktop / Windows App on Mac, iPhone and Android can log
# in to a full desktop session on this server.
#
# Security: LAN-only firewall preset, TLS 1.2+ only, no root logins, and only
# members of the 'rdp-users' group (admins are added) may connect. For access
# from outside your home, use a VPN; never forward port 3389 on your router.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

if [ "$DESKTOP" = none ] || ! has_extra rdp; then
    log "RDP not selected"; exit 0
fi

apt_install xrdp xorgxrdp ssl-cert

# Session to start for RDP users (the console session can keep running).
case "$DESKTOP" in
    xfce)     session=startxfce4 ;;
    kde)      session=startplasma-x11 ;;
    cinnamon) session=cinnamon-session ;;
esac
cat > /etc/xrdp/startwm.sh <<EOS
#!/bin/sh
# Managed by AouateOS (aouateos-setup). Starts the $DESKTOP desktop over RDP.
if test -r /etc/profile; then . /etc/profile; fi
if test -r /etc/default/locale; then . /etc/default/locale; export LANG LANGUAGE; fi
unset DBUS_SESSION_BUS_ADDRESS XDG_RUNTIME_DIR
exec dbus-run-session -- $session
EOS
chmod 0755 /etc/xrdp/startwm.sh

# TLS only, modern protocols, strong ciphers; xrdp's key is readable via ssl-cert.
ini=/etc/xrdp/xrdp.ini
sed -i -e 's/^security_layer=.*/security_layer=tls/' \
       -e 's/^crypt_level=.*/crypt_level=high/' \
       -e 's/^ssl_protocols=.*/ssl_protocols=TLSv1.2, TLSv1.3/' "$ini"
grep -q '^ssl_protocols=' "$ini" || sed -i '/^\[Globals\]/a ssl_protocols=TLSv1.2, TLSv1.3' "$ini"
usermod -aG ssl-cert xrdp

# Only rdp-users may log in; never root.
getent group rdp-users >/dev/null || groupadd --system rdp-users
for u in $(getent group sudo admins | cut -d: -f4 | tr ',' ' ' | tr ' ' '\n' | sort -u); do
    [ -n "$u" ] && usermod -aG rdp-users "$u"
done
ses=/etc/xrdp/sesman.ini
sed -i -e 's/^AllowRootLogin=.*/AllowRootLogin=false/' \
       -e 's/^AlwaysGroupCheck=.*/AlwaysGroupCheck=true/' \
       -e 's/^TerminalServerUsers=.*/TerminalServerUsers=rdp-users/' "$ses"
grep -q '^TerminalServerUsers=' "$ses" || sed -i '/^\[Security\]/a TerminalServerUsers=rdp-users' "$ses"
grep -q '^AlwaysGroupCheck=' "$ses" || sed -i '/^\[Security\]/a AlwaysGroupCheck=true' "$ses"

systemctl enable xrdp xrdp-sesman
systemctl restart xrdp-sesman xrdp
aouateos-firewall enable rdp
log "RDP ready: connect to $(primary_ipv4):3389 as a member of rdp-users"
