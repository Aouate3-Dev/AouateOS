#!/bin/bash
# What SteamOS tunes for streaming: kernel limits games need, input devices
# for remote controllers, GameMode, Gamescope, an optional virtual monitor for
# servers with no screen, and an optional Sunshine (Moonlight) host.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

has_extra steam || has_extra sunshine || has_extra headless || { log "streaming not selected"; exit 0; }
[ "$DESKTOP" != none ] || { log "streaming needs a desktop; skipping"; exit 0; }

# Games such as Hogwarts Legacy crash below this; SteamOS sets the same value.
cat > /etc/sysctl.d/80-aouateos-gaming.conf <<'EOF'
vm.max_map_count = 2147483642
# Bigger UDP buffers: fewer dropped frames when streaming over Wi-Fi.
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
EOF
sysctl --system >/dev/null 2>&1 || true

# Virtual input devices for remote controllers, keyboards and mice.
echo uinput > /etc/modules-load.d/aouateos-uinput.conf
modprobe uinput 2>/dev/null || true
cat > /etc/udev/rules.d/60-aouateos-uinput.rules <<'EOF'
KERNEL=="uinput", SUBSYSTEM=="misc", MODE="0660", GROUP="input", OPTIONS+="static_node=uinput"
EOF
udevadm control --reload-rules 2>/dev/null || true
add_user_groups input

wait_online
apt_install_available gamemode mangohud gamescope

# ---- virtual monitor for a server with no screen attached ----
if has_extra headless; then
    case "$(gpu_vendors)" in
    *0x10de*)
        install -d /etc/X11/xorg.conf.d
        cat > /etc/X11/xorg.conf.d/20-aouateos-headless.conf <<'EOF'
# Pretend a 1920x1080 monitor is attached so the desktop (and Steam) can run.
Section "Device"
    Identifier "AouateOSGPU"
    Driver "nvidia"
    Option "AllowEmptyInitialConfiguration" "True"
    Option "ConnectedMonitor" "DFP-0"
EndSection
Section "Screen"
    Identifier "AouateOSScreen"
    Device "AouateOSGPU"
    DefaultDepth 24
    SubSection "Display"
        Depth 24
        Virtual 1920 1080
    EndSubSection
EndSection
EOF
        ;;
    *)
        conn=""
        for c in /sys/class/drm/card*-HDMI-A-* /sys/class/drm/card*-DP-* /sys/class/drm/card*-DVI-*; do
            [ -e "$c" ] || continue
            conn=$(basename "$c" | sed 's/^card[0-9]*-//')
            break
        done
        if [ -n "$conn" ]; then
            install -d /etc/default/grub.d
            cat > /etc/default/grub.d/91-aouateos-headless.cfg <<EOF
# Force the $conn connector on at 1080p60 even with no monitor attached.
GRUB_CMDLINE_LINUX_DEFAULT="\${GRUB_CMDLINE_LINUX_DEFAULT} video=$conn:1920x1080@60e"
EOF
            update-grub >/dev/null 2>&1 || true
            log "virtual monitor on $conn"
        else
            log "no spare video connector found for a virtual monitor; skipped"
        fi
        ;;
    esac
    request_reboot
fi

# ---- Sunshine (Moonlight host), optional ----
if has_extra sunshine; then
    deb=$(mktemp --suffix=.deb)
    if retry 3 curl -fsSL -o "$deb" \
        https://github.com/LizardByte/Sunshine/releases/latest/download/sunshine-debian-trixie-amd64.deb; then
        apt_install "$deb" || log "Sunshine install failed"
        if id gamer >/dev/null 2>&1; then
            install -d -o gamer -g gamer /home/gamer/.config/autostart
            cat > /home/gamer/.config/autostart/sunshine.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Sunshine
Exec=sunshine
X-GNOME-Autostart-enabled=true
EOF
            chown gamer:gamer /home/gamer/.config/autostart/sunshine.desktop
        fi
        aouateos-firewall enable sunshine
        log "Sunshine installed. Set its password at https://<server>:47990 and pair Moonlight with the PIN"
    else
        log "could not download Sunshine; install it later from github.com/LizardByte/Sunshine"
    fi
    rm -f "$deb"
fi
log "streaming tuning applied"
