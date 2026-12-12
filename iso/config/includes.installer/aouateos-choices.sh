#!/bin/sh
# Runs inside the Debian installer (preseed/late_command). Asks the
# AouateOS questions and saves the answers into the installed system for
# first boot. Every question can be preseeded for unattended installs.
. /usr/share/debconf/confmodule
# Load the questions unless a preseed early_command already did (reloading
# could drop preseeded answers).
db_metaget aouateos/desktop description >/dev/null 2>&1 \
    || debconf-loadtemplate aouateos /aouateos.templates
db_fget aouateos/extras seen || true
EXTRAS_PRESEEDED=$RET

# Pre-select the NVIDIA driver / touchscreen support when the hardware exists.
extras="steam, desktop-apps, rdp"
for d in /sys/bus/pci/devices/*; do
    [ "$(cat "$d/vendor" 2>/dev/null)" = "0x10de" ] || continue
    case "$(cat "$d/class" 2>/dev/null)" in 0x03*) extras="$extras, nvidia" ;; esac
done
# A touchscreen is an input device with the INPUT_PROP_DIRECT property (bit 1)
# and absolute axes; pens on screens count too.
for d in /sys/class/input/input*; do
    p=$(cat "$d/properties" 2>/dev/null) || continue
    a=$(cat "$d/capabilities/abs" 2>/dev/null) || continue
    [ "$a" != 0 ] || continue
    if [ $(( 0x${p##* } & 2 )) -ne 0 ]; then extras="$extras, touch"; break; fi
done
# No monitor attached to a GPU (all video connectors report disconnected):
# offer the virtual monitor so game streaming still works.
conn=0; live=0
for c in /sys/class/drm/card*-HDMI-A-* /sys/class/drm/card*-DP-* /sys/class/drm/card*-DVI-*; do
    [ -e "$c/status" ] || continue
    conn=$((conn + 1))
    [ "$(cat "$c/status" 2>/dev/null)" = connected ] && live=$((live + 1))
done
[ "$conn" -gt 0 ] && [ "$live" -eq 0 ] && extras="$extras, headless"
[ "$EXTRAS_PRESEEDED" = true ] || db_set aouateos/extras "$extras"

db_input critical aouateos/desktop || true
db_go || true
db_get aouateos/desktop; desktop="$RET"

db_input critical aouateos/extras || true
db_go || true
db_get aouateos/extras; extras=$(echo "$RET" | tr -d ',')

db_input critical aouateos/toolkits || true
db_go || true
db_get aouateos/toolkits; toolkits=$(echo "$RET" | tr -d ',')

autologin=false
case " $extras " in
    *" steam "*)
        if [ "$desktop" != none ]; then
            db_input critical aouateos/gamer-autologin || true
            db_go || true
            db_get aouateos/gamer-autologin; autologin="$RET"
        fi
        ;;
esac

db_input critical aouateos/notify || true
db_go || true
db_get aouateos/notify; notify="$RET"

mkdir -p /target/etc/aouateos
cat > /target/etc/aouateos/install-choices.conf <<CONF
# Chosen in the installer. Change with: sudo aouateos-setup
DESKTOP=$desktop
EXTRAS="$extras"
GAMER_AUTOLOGIN=$autologin
NOTIFY=$notify
TOOLKITS="$toolkits"
CONF
exit 0
