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

# Pre-select the NVIDIA driver when an NVIDIA display controller exists.
for d in /sys/bus/pci/devices/*; do
    [ "$EXTRAS_PRESEEDED" = true ] && break
    [ "$(cat "$d/vendor" 2>/dev/null)" = "0x10de" ] || continue
    case "$(cat "$d/class" 2>/dev/null)" in
        0x03*) db_set aouateos/extras "steam, nvidia, desktop-apps, rdp" ;;
    esac
done

db_input critical aouateos/desktop || true
db_go || true
db_get aouateos/desktop; desktop="$RET"

db_input critical aouateos/extras || true
db_go || true
db_get aouateos/extras; extras=$(echo "$RET" | tr -d ',')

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
CONF
exit 0
