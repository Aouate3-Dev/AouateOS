#!/bin/sh
# "Steam Big Picture (Gamescope)" login session: a console-style box that boots
# straight into Steam's full screen controller interface.
if command -v gamescope >/dev/null 2>&1; then
    exec gamescope -e -f -- steam -gamepadui
fi
exec steam -gamepadui
