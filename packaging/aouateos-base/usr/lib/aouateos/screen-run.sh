#!/bin/sh
# Started by aouateos-screen.service. Shares this machine's screen on a private socket that only root
# can open, for the web panel to relay. There is no network port: if this x11vnc can't do that, it
# refuses to run rather than share the screen on the network.
# Exit code 78 = don't try again (systemd won't restart it).
sock=${AOUATEOS_SCREEN_SOCK:-/run/aouateos-screen/screen.sock}
xdir=${AOUATEOS_X11_DIR:-/tmp/.X11-unix}
fb=${AOUATEOS_FB:-/dev/fb0}
X11VNC=${AOUATEOS_X11VNC:-x11vnc}

command -v "$X11VNC" >/dev/null 2>&1 || { echo "x11vnc is not installed (sudo apt install x11vnc)" >&2; exit 78; }
# `-unixsock PATH -rfbport 0` is meant to mean no TCP port, but Debian's x11vnc still opens 5900; the
# service's PrivateNetwork=yes keeps that port unreachable, and -localhost is a second guard.
"$X11VNC" -help 2>&1 | grep -q -- '-rfbport 0' || {
    echo "this x11vnc can't listen on a private socket only; not sharing the screen over the network" >&2
    exit 78
}
umask 077
mkdir -p "$(dirname "$sock")"
rm -f "$sock"

# A desktop machine waits for the display to come up (the login screen); a machine without one shares
# the text console.
mode=${AOUATEOS_SCREEN_MODE:-}
if [ -z "$mode" ]; then
    if systemctl is-enabled --quiet display-manager.service 2>/dev/null; then mode=x; else mode=console; fi
fi

if [ "$mode" = x ]; then
    while :; do
        d=$(ls "$xdir" 2>/dev/null | sed -n 's/^X\([0-9][0-9]*\)$/\1/p' | sort -n | head -n 1)
        [ -n "$d" ] && break
        sleep 2
    done
    exec "$X11VNC" -display ":$d" -auth guess -unixsock "$sock" -rfbport 0 -localhost -noipv6 -nopw -forever -shared \
        -xkb -xrandr -repeat -quiet
else
    while [ ! -e "$fb" ]; do sleep 2; done
    exec "$X11VNC" -rawfb console -pipeinput UINPUT -unixsock "$sock" -rfbport 0 -localhost -noipv6 -nopw -forever -shared -quiet
fi
