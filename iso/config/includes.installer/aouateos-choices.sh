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

# Wi-Fi: with no cable, first boot has no network to download from. The
# installer needn't be online (it copies the live system), so ask for the
# network here and write it the way the installer itself would, as an
# ifupdown entry that first boot hands to NetworkManager. Works the same in
# the text installer; can be preseeded (aouateos/wifi-ssid, aouateos/wifi-pass).
wifidev=""
wired=0
for d in /sys/class/net/*; do
    n=${d##*/}
    [ "$n" = lo ] && continue
    if [ -d "$d/wireless" ] || [ -d "$d/phy80211" ]; then
        [ -n "$wifidev" ] || wifidev=$n
    elif [ -e "$d/device" ] && [ "$(cat "$d/carrier" 2>/dev/null)" = 1 ]; then
        wired=1
    fi
done
db_fget aouateos/wifi-ssid seen || true
ssid_seen=$RET
if [ -n "$wifidev" ] && ! grep -qs '^[[:space:]]*wpa-ssid' /target/etc/network/interfaces \
    && { [ "$ssid_seen" = true ] || [ "$wired" = 0 ]; }; then
    tries=0
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1))
        if [ "$ssid_seen" != true ]; then
            db_input critical aouateos/wifi-ssid || true
            db_go || true
        fi
        db_get aouateos/wifi-ssid; ssid="$RET"
        [ -n "$ssid" ] || break
        if [ "$ssid_seen" != true ]; then
            db_input critical aouateos/wifi-pass || true
            db_go || true
        fi
        db_get aouateos/wifi-pass; psk="$RET"
        ok=1
        [ "$(printf %s "$ssid" | wc -c)" -le 32 ] || ok=0
        printf %s "$ssid$psk" | grep -q '[[:cntrl:]]' && ok=0
        if [ -n "$psk" ]; then
            len=$(printf %s "$psk" | wc -c)
            if [ "$len" -eq 64 ]; then
                printf %s "$psk" | grep -qE '^[0-9A-Fa-f]{64}$' || ok=0
            elif [ "$len" -lt 8 ] || [ "$len" -gt 63 ]; then
                ok=0
            fi
        fi
        if [ "$ok" = 1 ]; then
            mkdir -p /target/etc/network
            [ -s /target/etc/network/interfaces ] \
                || printf 'auto lo\niface lo inet loopback\n' > /target/etc/network/interfaces
            (
                umask 077
                {
                    printf '\n# Wi-Fi network chosen in the AouateOS installer.\n'
                    printf 'allow-hotplug %s\niface %s inet dhcp\n' "$wifidev" "$wifidev"
                    printf '    wpa-ssid %s\n' "$ssid"
                    if [ -n "$psk" ]; then printf '    wpa-psk %s\n' "$psk"; else printf '    wpa-key-mgmt NONE\n'; fi
                } >> /target/etc/network/interfaces
            )
            chmod 600 /target/etc/network/interfaces
            break
        fi
        # Wrong input: say so, then ask again (a preseeded answer isn't retried).
        [ "$ssid_seen" != true ] || break
        db_input critical aouateos/wifi-invalid || true
        db_go || true
        db_reset aouateos/wifi-ssid || true
        db_reset aouateos/wifi-pass || true
    done
fi
# Don't leave the password in the installer's database.
db_set aouateos/wifi-pass "" || true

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
