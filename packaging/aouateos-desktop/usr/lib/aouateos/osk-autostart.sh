#!/bin/sh
# At login on a touchscreen install: keep the on-screen keyboard running (it stays hidden until
# a text field is tapped, or the keyboard button on the panel is pressed).
[ -e /etc/aouateos/touch-kit ] || exit 0
exec /usr/bin/aouateos-osk start
