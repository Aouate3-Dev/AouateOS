#!/bin/bash
# Touchscreen support: on-screen keyboard on the desktop and the login
# screen, touch-friendly browser scrolling, pen drivers, screen-rotation
# sensor, and the AouateOS calibration tool (aouateos-touch-calibrate).
#
# Basic touch (tap, drag, two-finger scroll where the app supports it)
# works on every desktop through libinput without this step.
set -euo pipefail
# shellcheck source=/dev/null
. /usr/lib/aouateos/lib.sh
load_choices

if [ "$DESKTOP" = none ] || ! has_extra touch; then
    log "touchscreen support not selected"; exit 0
fi

# Drivers and tools shared by all desktops. python3-tk runs the calibrator;
# xinput applies calibration live on X11; iio-sensor-proxy reads tablet
# rotation sensors (KDE rotates automatically with it).
apt_install xserver-xorg-input-libinput xserver-xorg-input-wacom libinput-tools \
    xinput x11-xserver-utils python3-tk iio-sensor-proxy at-spi2-core libglib2.0-bin \
    python3-evdev

# Onboard (XFCE, Cinnamon, KDE on X11). Debian 13's own build has known
# problems (no keyboard on the LightDM login screen, crashes without the
# accessibility bus), so prefer the newer trixie-backports build.
# Our own file is always rewritten (with the keyring worked out first), so
# a broken copy from an earlier attempt can never block apt.
BPFILE=/etc/apt/sources.list.d/aouateos-backports.sources
rm -f "$BPFILE"
if ! grep -rqsE '^[^#]*trixie-backports' /etc/apt/sources.list /etc/apt/sources.list.d/; then
    key=$(debian_keyring)
    cat > "$BPFILE" <<EOF
# Added by AouateOS for a newer Onboard on-screen keyboard. Backports are
# never installed unless asked for by name (apt install -t trixie-backports).
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie-backports
Components: main contrib non-free-firmware
Signed-By: $key
EOF
fi
retry 3 apt-get update -q || log "package list refresh had errors; trying anyway"
if ! apt_install -t trixie-backports onboard onboard-common onboard-data; then
    log "backports Onboard unavailable; using Debian 13's"
    apt_install onboard onboard-data
fi

# Onboard defaults for every user: pop up when a text field is tapped,
# keep a small floating button to open it by hand, and turn on the
# accessibility bus that auto-show needs.
cat > /usr/share/glib-2.0/schemas/90_aouateos-touch.gschema.override <<'EOF'
[org.onboard]
show-status-icon=true
start-minimized=true

[org.onboard.auto-show]
enabled=true

[org.onboard.icon-palette]
in-use=true

[org.gnome.desktop.interface]
toolkit-accessibility=true

[org.gnome.desktop.a11y.applications]
screen-keyboard-enabled=true
EOF
glib-compile-schemas /usr/share/glib-2.0/schemas/

case "$DESKTOP" in
    xfce|cinnamon)
        # Keyboard on the login screen (accessibility menu in the greeter).
        if [ -f /etc/lightdm/lightdm-gtk-greeter.conf ] || dpkg -s lightdm-gtk-greeter >/dev/null 2>&1; then
            install -d /etc/lightdm/lightdm-gtk-greeter.conf.d
            cat > /etc/lightdm/lightdm-gtk-greeter.conf.d/50-aouateos-touch.conf <<'EOF'
[greeter]
keyboard=onboard --xid
a11y-states=+keyboard
indicators=~host;~spacer;~clock;~spacer;~a11y;~power
EOF
        fi
        if dpkg -s slick-greeter >/dev/null 2>&1; then
            install -d /usr/share/glib-2.0/schemas
            cat > /usr/share/glib-2.0/schemas/91_aouateos-slick-greeter.gschema.override <<'EOF'
[x.dm.slick-greeter]
onscreen-keyboard=true
EOF
            glib-compile-schemas /usr/share/glib-2.0/schemas/
        fi
        if [ "$DESKTOP" = cinnamon ]; then
            # Cinnamon's own on-screen keyboard, shown when a text field gets focus.
            cat > /usr/share/glib-2.0/schemas/92_aouateos-cinnamon-touch.gschema.override <<'EOF'
[org.cinnamon.keyboard]
keyboard-type='touch'
activation-mode='accessible'
EOF
            glib-compile-schemas /usr/share/glib-2.0/schemas/
        fi
        ;;
    kde)
        # Login screen: SDDM's Qt virtual keyboard (Breeze hides it when a
        # real keyboard is present). Plasma's Wayland session uses Maliit
        # for the desktop; Onboard covers the X11 session.
        apt_install qt6-virtualkeyboard-plugin sddm-theme-debian-breeze maliit-keyboard
        install -d /etc/sddm.conf.d
        cat > /etc/sddm.conf.d/50-aouateos-touch.conf <<'EOF'
[General]
InputMethod=qtvirtualkeyboard
EOF
        install -d /etc/xdg
        if ! grep -qs '^InputMethod=' /etc/xdg/kwinrc; then
            printf '[Wayland]\nInputMethod[$e]=/usr/share/applications/com.github.maliit.keyboard.desktop\nVirtualKeyboardEnabled=true\n' >> /etc/xdg/kwinrc
        fi
        ;;
esac

# This is a touchscreen install: switches on the keyboard at every login (and the XFCE panel
# button for it) and the long-press = right-click service. Both look for this file.
install -d /etc/aouateos
: > /etc/aouateos/touch-kit
if [ ! -e /etc/aouateos/longpress.conf ]; then
    cat > /etc/aouateos/longpress.conf <<'EOF'
# Hold a finger still on the touchscreen to right-click.
ENABLED=yes
# How long to hold, in milliseconds.
HOLD_MS=600
# How far the finger may wander and still count as holding (percent of the screen size).
MOVE_PERCENT=1.5
EOF
fi
systemctl daemon-reload 2>/dev/null || true
systemctl enable aouateos-longpress.service 2>/dev/null || true
systemctl restart aouateos-longpress.service 2>/dev/null || true
install -D -m 0644 /usr/share/aouateos/touch/aouateos-keyboard.desktop \
    /usr/local/share/applications/aouateos-keyboard.desktop

# A touchscreen with a battery is a tablet: the power button puts it to sleep (and closing it, if
# it has a lid), with battery-friendly settings. Only set once; change it later with
# "aouateos-hw set tablet off" or the panel's Settings page.
if has_touchscreen && ls /sys/class/power_supply/BAT* >/dev/null 2>&1 && command -v aouateos-hw >/dev/null 2>&1 \
        && ! grep -qs '^tablet=' /etc/aouateos/hw.conf; then
    aouateos-hw set tablet on && log "tablet detected: the power button now sleeps the machine"
fi

# The hardware-button helper (volume, "3 dots" and P1 buttons) reads /dev/input as the person who
# is logged in, so administrators get the "input" group.
for u in $(getent group sudo admins 2>/dev/null | cut -d: -f4 | tr ',' ' '); do
    id -u "$u" >/dev/null 2>&1 && usermod -aG input "$u" 2>/dev/null || true
done

# Show "Touchscreen calibration" in the menu only on touch installs.
install -D -m 0644 /usr/share/aouateos/touch/aouateos-touch-calibrate.desktop \
    /usr/local/share/applications/aouateos-touch-calibrate.desktop
log "touchscreen support ready; calibrate from the menu: Touchscreen calibration"
