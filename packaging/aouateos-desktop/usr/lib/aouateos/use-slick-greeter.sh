#!/bin/bash
# Show the login screen as picture tiles for each account (slick-greeter)
# instead of a typed user name. Only switches when slick-greeter is really
# installed, so a failed download never leaves the machine without a login screen.
set -eu
if dpkg -s slick-greeter >/dev/null 2>&1 && [ -e /usr/share/xgreeters/slick-greeter.desktop ]; then
    install -d /etc/lightdm/lightdm.conf.d
    cat > /etc/lightdm/lightdm.conf.d/40-aouateos-greeter.conf <<'CONF'
[Seat:*]
greeter-session=slick-greeter
greeter-hide-users=false
CONF
    # Dark login screen to match the desktop, when a dark theme is installed.
    for t in Greybird-dark Adwaita-dark; do
        if [ -d "/usr/share/themes/$t" ]; then
            if [ ! -e /etc/lightdm/slick-greeter.conf ] || grep -q '^# AouateOS' /etc/lightdm/slick-greeter.conf; then
                printf '# AouateOS: dark login screen\n[Greeter]\ntheme-name=%s\n' "$t" > /etc/lightdm/slick-greeter.conf
            fi
            break
        fi
    done
    echo "login screen: account tiles (slick-greeter)"
else
    rm -f /etc/lightdm/lightdm.conf.d/40-aouateos-greeter.conf
    echo "slick-greeter not installed; keeping the existing login screen" >&2
    exit 1
fi
