#!/bin/bash
# Install the desktop environment chosen in the installer.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

common=(xorg zenity pkexec polkitd pipewire-audio wireplumber xdg-user-dirs fonts-noto-core
        fonts-noto-color-emoji firefox-esr network-manager upower)
# NetworkManager runs the LAN bridge on desktop installs (step 61), so the
# tray applet for each desktop shows and edits the real connection.
case "$DESKTOP" in
    none)
        log "headless install: no desktop"
        exit 0 ;;
    xfce)
        # mate-polkit: XFCE has no password-prompt agent of its own in Debian 13.
        pkgs=(xfce4 mate-polkit xfce4-goodies xfce4-terminal lightdm lightdm-gtk-greeter slick-greeter
              light-locker pavucontrol network-manager-gnome
              xfce4-power-manager xfce4-power-manager-plugins xfce4-pulseaudio-plugin
              python3-gi gir1.2-gtk-3.0 gir1.2-lightdm-1 blueman)
        dm=lightdm ;;
    kde)
        # X11 session too: Steam Remote Play is most reliable on X11.
        pkgs=(kde-plasma-desktop kwin-x11 sddm konsole dolphin plasma-pa polkit-kde-agent-1 plasma-nm)
        dm=sddm ;;
    cinnamon)
        pkgs=(cinnamon-core lightdm slick-greeter gnome-terminal pavucontrol network-manager-gnome python3-gi gir1.2-gtk-3.0 gir1.2-lightdm-1)
        dm=lightdm ;;
    *)
        log "unknown DESKTOP=$DESKTOP"; exit 1 ;;
esac

wait_online
retry 3 apt-get update -q
apt_install --no-install-recommends "${common[@]}" "${pkgs[@]}"

# Dark theme parts: window borders and menus go dark with these (aouateos-theme).
apt_install_available greybird-gtk-theme gnome-themes-extra gsettings-desktop-schemas

if has_extra desktop-apps; then
    # Everyday desktop use: browser (Firefox is in the base set), FTP/SFTP
    # client, SSH/RDP/VNC clients, media player, office, disks, archives.
    apt_install_available backintime-qt vlc libreoffice-calc libreoffice-writer \
        libreoffice-gtk3 gparted gnome-disk-utility file-roller filezilla remmina \
        remmina-plugin-rdp remmina-plugin-vnc putty evince \
        openvpn network-manager-openvpn flatpak obs-studio \
        cheese guvcview v4l-utils xdotool libnotify-bin alsa-utils pulseaudio-utils
    # VPN profiles (OpenVPN) are imported in the network applet's settings
    # (Cinnamon/XFCE: network-manager-openvpn-gnome, KDE: plasma-nm).
    case "$DESKTOP" in
        kde) apt_install_available plasma-nm ;;
        *) apt_install_available network-manager-openvpn-gnome ;;
    esac
    # Spotify and Bitwarden are not in Debian. Their publishers ship them on
    # Flathub, so install from there (a failure here never blocks first boot).
    if command -v flatpak >/dev/null 2>&1; then
        flatpak remote-add --system --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo \
            || log "couldn't add Flathub"
        for app in com.spotify.Client com.bitwarden.desktop; do
            flatpak install --system -y --noninteractive flathub "$app" \
                || log "couldn't install $app from Flathub; run: flatpak install flathub $app"
        done
    fi
    # Discord and Trillian are not in Debian either: aouateos-tools downloads the
    # publishers' own .deb files (64-bit PCs only; a failure never blocks first boot).
    if [ "$(dpkg --print-architecture)" = amd64 ]; then
        for app in discord trillian; do
            aouateos-tools install "$app" || log "couldn't install $app; run: sudo aouateos-tools install $app"
        done
    fi
fi

# Login screen with a picture tile per account (LightDM desktops).
if [ "$dm" = lightdm ]; then
    /usr/lib/aouateos/use-slick-greeter.sh || log "couldn't switch to the account-tile login screen"
fi

systemctl enable "$dm.service"
systemctl set-default graphical.target
request_reboot
log "desktop $DESKTOP installed ($dm); reboot pending"
