#!/bin/bash
# Install the desktop environment chosen in the installer.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

common=(xorg zenity pkexec polkitd pipewire-audio wireplumber xdg-user-dirs fonts-noto-core
        fonts-noto-color-emoji firefox-esr network-manager)
# NetworkManager runs the LAN bridge on desktop installs (step 61), so the
# tray applet for each desktop shows and edits the real connection.
case "$DESKTOP" in
    none)
        log "headless install: no desktop"
        exit 0 ;;
    xfce)
        # mate-polkit: XFCE has no password-prompt agent of its own in Debian 13.
        pkgs=(xfce4 mate-polkit xfce4-goodies xfce4-terminal lightdm lightdm-gtk-greeter
              light-locker pavucontrol network-manager-gnome)
        dm=lightdm ;;
    kde)
        # X11 session too: Steam Remote Play is most reliable on X11.
        pkgs=(kde-plasma-desktop kwin-x11 sddm konsole dolphin plasma-pa polkit-kde-agent-1 plasma-nm)
        dm=sddm ;;
    cinnamon)
        pkgs=(cinnamon-core lightdm slick-greeter gnome-terminal pavucontrol network-manager-gnome)
        dm=lightdm ;;
    *)
        log "unknown DESKTOP=$DESKTOP"; exit 1 ;;
esac

wait_online
retry 3 apt-get update -q
apt_install --no-install-recommends "${common[@]}" "${pkgs[@]}"

if has_extra desktop-apps; then
    # Everyday desktop use: browser (Firefox is in the base set), FTP/SFTP
    # client, SSH/RDP/VNC clients, media player, office, disks, archives.
    apt_install_available backintime-qt vlc libreoffice-calc libreoffice-writer \
        libreoffice-gtk3 gparted gnome-disk-utility file-roller filezilla remmina \
        remmina-plugin-rdp remmina-plugin-vnc putty evince
fi

systemctl enable "$dm.service"
systemctl set-default graphical.target
request_reboot
log "desktop $DESKTOP installed ($dm); reboot pending"
