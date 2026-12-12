#!/bin/bash
# Steam from Debian contrib (steam-installer) for Steam Remote Play, and an
# optional auto-login "gamer" account that starts Steam in Big Picture.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

has_extra steam || { log "Steam not selected"; exit 0; }
[ "$DESKTOP" != none ] || { log "Steam needs a desktop; skipping"; exit 0; }

dpkg --add-architecture i386
wait_online
retry 3 apt-get update -q

# The user accepted the Steam Subscriber Agreement in the installer.
for owner in steam-installer steam; do
    echo "$owner steam/question select I AGREE" | debconf-set-selections
    echo "$owner steam/license note" | debconf-set-selections
done
apt_install steam-installer steam-devices mesa-vulkan-drivers \
    mesa-vulkan-drivers:i386 libgl1-mesa-dri:i386 libglx-mesa0:i386

if [ "$GAMER_AUTOLOGIN" = true ]; then
    if ! id gamer >/dev/null 2>&1; then
        useradd -m -s /bin/bash -c "Steam streaming" -G audio,video,render,input gamer
        pw=$(head -c 64 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16)
        echo "gamer:$pw" | chpasswd
        ( umask 077; echo "$pw" > /etc/aouateos/gamer-password )
    fi
    # install -d makes missing parent directories as root, which left
    # ~/.config unwritable for the desktop session (KDE: "ksplashrc not
    # writable"). Create each level as the user.
    install -d -o gamer -g gamer -m 700 /home/gamer/.config
    install -d -o gamer -g gamer /home/gamer/.config/autostart
    cat > /home/gamer/.config/autostart/steam.desktop <<'DESK'
[Desktop Entry]
Type=Application
Name=Steam
Exec=/usr/lib/aouateos/steam-autostart
X-GNOME-Autostart-enabled=true
DESK
    chown -R gamer:gamer /home/gamer/.config

    case "$DESKTOP" in
        xfce|cinnamon)
            install -d /etc/lightdm/lightdm.conf.d
            printf '[Seat:*]\nautologin-user=gamer\nautologin-user-timeout=0\n' \
                > /etc/lightdm/lightdm.conf.d/50-aouateos-autologin.conf
            getent group autologin >/dev/null || groupadd -r autologin
            usermod -aG autologin gamer ;;
        kde)
            install -d /etc/sddm.conf.d
            printf '[Autologin]\nUser=gamer\nSession=plasmax11.desktop\n' \
                > /etc/sddm.conf.d/50-aouateos-autologin.conf ;;
    esac
fi

aouateos-firewall enable steam
log "Steam installed; sign in once on the server, then enable Remote Play"
