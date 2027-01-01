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

db_input critical aouateos/kernel || true
db_go || true
db_get aouateos/kernel; kernel="$RET"
[ "$kernel" = xanmod ] || kernel=standard

# Branding code (optional): validated by the installed system's own tool, so there
# is one list of codes. Wrong input is asked again, a preseeded answer isn't.
brand=""
if [ -x /target/usr/sbin/aouateos-brand ]; then
    db_fget aouateos/brandcode seen || true
    code_seen=$RET
    tries=0
    while [ "$tries" -lt 3 ]; do
        tries=$((tries + 1))
        [ "$code_seen" = true ] || { db_input critical aouateos/brandcode || true; db_go || true; }
        db_get aouateos/brandcode; code="$RET"
        [ -n "$code" ] || break
        if id=$(chroot /target /usr/sbin/aouateos-brand check "$code" 2>/dev/null); then brand=$id; break; fi
        [ "$code_seen" != true ] || break
        db_input critical aouateos/brandcode-invalid || true
        db_go || true
        db_reset aouateos/brandcode || true
    done
fi
db_set aouateos/brandcode "" || true

db_input critical aouateos/notify || true
db_go || true
db_get aouateos/notify; notify="$RET"

# Wi-Fi: with no cable, first boot has no network to download from. The
# installer needn't be online (it copies the live system), so ask for the
# network here and save it for first boot, which connects automatically
# (works the same in the text installer; preseed aouateos/wifi-ssid and
# aouateos/wifi-pass for unattended installs). A Wi-Fi card has no network
# interface until its firmware is loaded, so look for the card itself
# (PCI "network controller" class) as well as for an interface.
wifihw=0
wired=0
for d in /sys/class/net/*; do
    n=${d##*/}
    [ "$n" = lo ] && continue
    if [ -d "$d/wireless" ] || [ -d "$d/phy80211" ]; then
        wifihw=1
    elif [ -e "$d/device" ] && [ "$(cat "$d/carrier" 2>/dev/null)" = 1 ]; then
        wired=1
    fi
done
for d in /sys/bus/pci/devices/*; do
    case "$(cat "$d/class" 2>/dev/null)" in 0x0280*) wifihw=1 ;; esac
done
for d in /sys/class/ieee80211/*; do
    [ -e "$d" ] && wifihw=1
done
db_fget aouateos/wifi-ssid seen || true
ssid_seen=$RET
if [ "$wifihw" = 1 ] && ! grep -qs '^[[:space:]]*wpa-ssid' /target/etc/network/interfaces \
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
            # First boot (05-wifi) reads this, joins the network under the
            # interface's real name, then deletes the file.
            mkdir -p /target/etc/aouateos
            (
                umask 077
                printf '%s\n%s\n' "$ssid" "$psk" > /target/etc/aouateos/wifi-setup
            )
            chmod 600 /target/etc/aouateos/wifi-setup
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
KERNEL=$kernel
CONF
# Apply the brand now: it renames the system and rebuilds the boot splash and menu.
if [ -n "$brand" ] && [ "$brand" != aouateos ]; then
    in-target /usr/sbin/aouateos-brand apply "$brand" --quiet || true
fi
# Offline install: the install medium carries a local package repository (made by
# scripts/make-offline-repo.sh). Copy it to the new system; first boot installs from it.
if [ -f /cdrom/aouateos-offline/Release ] && [ -f /cdrom/aouateos-offline/Packages ]; then
    mkdir -p /target/var/lib/aouateos/offline
    if cp -a /cdrom/aouateos-offline /target/var/lib/aouateos/offline/repo; then
        in-target /usr/sbin/aouateos-offline on || true
    else
        rm -rf /target/var/lib/aouateos/offline
        echo "AOUATEOS: could not copy the offline package repository (disk full?); first boot will use the internet" >&2
    fi
fi

# Unattended install: the host name from the file wins over one the network handed out.
if [ -f /tmp/aouateos-auto-hostname ]; then
    autohost=$(cat /tmp/aouateos-auto-hostname)
    case $autohost in
        *[!A-Za-z0-9-]*|"") ;;
        *)
            printf '%s\n' "$autohost" > /target/etc/hostname
            if grep -q '^127\.0\.1\.1' /target/etc/hosts 2>/dev/null; then
                sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t$autohost/" /target/etc/hosts
            else
                printf '127.0.1.1\t%s\n' "$autohost" >> /target/etc/hosts
            fi
            ;;
    esac
    rm -f /tmp/aouateos-auto-hostname
fi

# Unattended install extras (aouateos-autoconf.sh left notes in /tmp).
if [ -f /tmp/aouateos-auto-user ]; then
    autouser=$(cat /tmp/aouateos-auto-user)
    if [ -f /tmp/aouateos-auto-chage ]; then
        # The password in the config file is on the USB stick: make the user replace it.
        in-target chage -d 0 "$autouser" || true
    fi
    # Tell the boot menu this machine is done, so a stick left in does not install again.
    if [ -d /target/boot/efi/EFI ]; then
        date -u +%FT%TZ > /target/boot/efi/EFI/aouateos-autoinstalled || true
    fi
    rm -f /tmp/aouateos-auto-user /tmp/aouateos-auto-chage /tmp/aouateos-install.conf
fi
exit 0
