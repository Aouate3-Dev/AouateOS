#!/bin/sh
# Unattended install from aouateos-install.conf (runs as the installer's early_command).
#
#   - Only acts when the kernel command line has aouateos.auto=1 (the boot menu's
#     "Unattended install" entry); otherwise it does nothing.
#   - Looks for aouateos-install.conf on the install medium, checks every value, and turns
#     it into installer answers. The first setting must be AUTOINSTALL=yes.
#   - It refuses (and falls back to the normal, asking installer) when anything is wrong,
#     and never touches a disk it was not told about: ERASE_DISK=yes is required, and
#     DISK=auto only works when there is exactly one internal disk.
#
#   aouateos-autoconf.sh --check FILE     validate FILE and print what it would do
#
# Test hooks (environment): AOUATEOS_DEVROOT, AOUATEOS_CMDLINE, AOUATEOS_CONF_FILE, AOUATEOS_SYS (/sys/block),
# AOUATEOS_TEMPLATES, DEBCONF_SET_SELECTIONS, DEBCONF_SET, AOUATEOS_AUTO_DIR.
CMDLINE=${AOUATEOS_CMDLINE:-/proc/cmdline}
SYSBLOCK=${AOUATEOS_SYS:-/sys/block}
TEMPLATES=${AOUATEOS_TEMPLATES:-/aouateos.templates}
SETSEL=${DEBCONF_SET_SELECTIONS:-debconf-set-selections}
SETONE=${DEBCONF_SET:-debconf-set}
AUTODIR=${AOUATEOS_AUTO_DIR:-/tmp}
CONF=${AOUATEOS_CONF_FILE:-}
CHECK=0
DEVROOT=${AOUATEOS_DEVROOT:-}   # test hook: prefix for /dev paths
[ "${1:-}" = --check ] && { CHECK=1; CONF=${2:?usage: --check FILE}; AOUATEOS_NO_CONSOLE=1; }

DEBUGTTY=$(sed -n 's/.*aouateos\.debugtty=\([^ ]*\).*/\1/p' "$CMDLINE" 2>/dev/null | head -n 1)
log() {
    echo "AOUATEOS-AUTO: $*" >&2
    logger -t aouateos-auto "$*" 2>/dev/null || true
    # Also on the console (the serial log in the CI tests shows it there).
    # CI: a second serial port (aouateos.debugtty=/dev/ttyS1) gets every message.
    [ -z "$DEBUGTTY" ] || { echo "AOUATEOS-AUTO: $*" > "$DEBUGTTY"; } 2>/dev/null || true
    [ -n "${AOUATEOS_NO_CONSOLE:-}" ] || { echo "AOUATEOS-AUTO: $*" > /dev/console; } 2>/dev/null || true
}
# Fall back to the normal installer: ask questions again.
# (Exit status 3 also works from inside $( ), where a plain exit 0 would let the script go on.)
bail() {
    log "NOT installing unattended: $*"
    if [ "$CHECK" = 1 ]; then exit 1; fi
    "$SETONE" debconf/priority high >/dev/null 2>&1 || true
    exit 3
}
rc=0
trap 'rc=$?; [ "$rc" = 3 ] && exit 0' EXIT

if [ "$CHECK" = 0 ]; then
    grep -qw 'aouateos.auto=1' "$CMDLINE" 2>/dev/null || exit 0
fi

# ---- find the file on the install medium (the installer has not mounted it yet) ----
MEDIUM_DEV=""
m=""; i=0
scan_once() {
    # The medium may already be mounted by the installer.
    if [ -f /cdrom/aouateos-install.conf ]; then
        cp /cdrom/aouateos-install.conf /tmp/aouateos-install.conf && CONF=/tmp/aouateos-install.conf && return 0
    fi
    mkdir -p /tmp/aconf
    for dev in /dev/sr* /dev/sd* /dev/vd* /dev/nvme*n* /dev/mmcblk*; do
        [ -b "$dev" ] || continue
        b=${dev#/dev/}; base=$b
        case "$b" in nvme*p[0-9]*|mmcblk*p[0-9]*) base=${b%p[0-9]*} ;; sr*) ;; *) base=$(echo "$b" | sed 's/[0-9]*$//') ;; esac
        # Only removable media: a USB stick or optical drive, never the internal disks.
        case "$base" in sr*) ;; *)
            [ "$(cat "$SYSBLOCK/$base/removable" 2>/dev/null)" = 1 ] \
                || readlink -f "$SYSBLOCK/$base" 2>/dev/null | grep -q /usb || continue ;;
        esac
        if mount -o ro "$dev" /tmp/aconf 2>/dev/null; then
            if [ -f /tmp/aconf/aouateos-install.conf ]; then
                cp /tmp/aconf/aouateos-install.conf /tmp/aouateos-install.conf
                MEDIUM_DEV=$base
                umount /tmp/aconf 2>/dev/null
                CONF=/tmp/aouateos-install.conf
                return 0
            fi
            umount /tmp/aconf 2>/dev/null
        fi
    done
    return 1
}
find_conf() {
    [ -n "$CONF" ] && return 0
    # This runs very early in the installer: the USB and file system drivers may not be
    # loaded yet, and a USB stick takes a few seconds to appear. Load them and keep looking.
    for m in usb-storage uas sd_mod sr_mod isofs udf vfat ext4 nls_utf8 nls_cp437 nls_iso8859-1; do
        modprobe -q "$m" 2>/dev/null || true
    done
    i=0
    while [ "$i" -lt "${AOUATEOS_FIND_TRIES:-45}" ]; do
        scan_once && return 0
        i=$((i + 1))
        [ "$i" = 1 ] && log "looking for aouateos-install.conf on the install medium..."
        if [ -n "$DEBUGTTY" ] && [ $((i % 10)) = 1 ]; then
            { echo "AOUATEOS-AUTO: try $i: mounts: $(grep -E 'cdrom|sr0|sda|vd' /proc/mounts | tr '\n' ';')"
              echo "AOUATEOS-AUTO: try $i: /cdrom: $(ls /cdrom 2>&1 | tr '\n' ' ')"
              echo "AOUATEOS-AUTO: try $i: block: $(ls /dev/sr* /dev/sd* /dev/vd* 2>&1 | tr '\n' ' ')"; } > "$DEBUGTTY" 2>/dev/null || true
        fi
        udevadm settle -t 2 2>/dev/null || sleep 1
        sleep 1
    done
    return 1
}
find_conf || bail "aouateos-install.conf not found on the install medium"
[ -r "$CONF" ] || bail "cannot read $CONF"

# ---- read settings: KEY=value lines, # comments, optional "quotes" ----
get() { # key default
    v=$(sed -e 's/\r$//' "$CONF" | sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*//p" | tail -n 1 | sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")
    [ -n "$v" ] && printf '%s' "$v" || printf '%s' "${2:-}"
}
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }
yes() { case "$(lower "$1")" in yes|true|on|1) return 0 ;; *) return 1 ;; esac; }

# The very first setting decides everything.
first=$(sed -e 's/\r$//' "$CONF" | grep -v '^[[:space:]]*\(#\|$\)' | head -n 1 | sed 's/[[:space:]]//g')
case "$(lower "$first")" in
autoinstall=yes|autoinstall=true|autoinstall=on|autoinstall=1) ;;
autoinstall=*) bail "AUTOINSTALL is off in aouateos-install.conf (installing normally)" ;;
*) bail "the first setting in aouateos-install.conf must be AUTOINSTALL=yes or AUTOINSTALL=no" ;;
esac

# ---- every value is checked before it is used ----
need() { # value regex what
    printf '%s' "$1" | grep -Eq "$2" || bail "$3 is not valid: '$1'"
}
nocontrol() { printf '%s' "$1" | LC_ALL=C grep -q '[[:cntrl:]]' && bail "$2 contains control characters"; return 0; }

yes "$(get ERASE_DISK no)" || bail "ERASE_DISK=yes is required (the install erases the whole disk)"

HOSTNAME_=$(get HOSTNAME aouateos);   need "$HOSTNAME_" '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$' HOSTNAME
DOMAIN=$(get DOMAIN lan);             need "$DOMAIN" '^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$' DOMAIN
USERNAME_=$(get USERNAME admin);      need "$USERNAME_" '^[a-z][a-z0-9_-]{0,31}$' USERNAME
case "$USERNAME_" in root|daemon|bin|sys|nobody|www-data) bail "USERNAME '$USERNAME_' is reserved" ;; esac
FULLNAME=$(get FULLNAME Administrator); nocontrol "$FULLNAME" FULLNAME
PASSWORD=$(get PASSWORD ""); HASH=$(get PASSWORD_HASH "")
[ -n "$PASSWORD" ] || [ -n "$HASH" ] || bail "set PASSWORD or PASSWORD_HASH (an install nobody can log in to is not useful)"
nocontrol "$PASSWORD" PASSWORD
[ -z "$HASH" ] || need "$HASH" '^\$[0-9a-z]+\$[./A-Za-z0-9$,=+-]+$' PASSWORD_HASH
LOCALE=$(get LOCALE en_US.UTF-8);     need "$LOCALE" '^[a-z]{2,3}_[A-Z]{2}(\.UTF-8)?$' LOCALE
KEYMAP=$(get KEYMAP us);              need "$KEYMAP" '^[a-z0-9_-]{1,20}$' KEYMAP
TZ_=$(get TIMEZONE UTC);              need "$TZ_" '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){0,2}$' TIMEZONE
DESKTOP=$(lower "$(get DESKTOP xfce)")
case "$DESKTOP" in xfce|kde|cinnamon|none) ;; *) bail "DESKTOP must be xfce, kde, cinnamon or none" ;; esac
KERNEL=$(lower "$(get KERNEL standard)")
case "$KERNEL" in standard|xanmod) ;; *) bail "KERNEL must be standard or xanmod" ;; esac
NONET=no; yes "$(get OFFLINE_INSTALL no)" && NONET=yes   # no network during the install itself
AFTER=$(lower "$(get AFTER_INSTALL reboot)")
case "$AFTER" in reboot|poweroff) ;; *) bail "AFTER_INSTALL must be reboot or poweroff" ;; esac

# Choice lists come from the installer's own questions, so they cannot drift apart.
choices() { sed -n "/^Template: aouateos\\/$1\$/,/^\$/p" "$TEMPLATES" 2>/dev/null | sed -n 's/^Choices-C: //p' | tr -d ' ' | tr ',' ' '; }
list_ok() { # name key  -> prints "a, b, c" from a comma/space separated value
    raw=$(get "$2" "$3"); out=""
    for w in $(printf '%s' "$raw" | tr ',' ' '); do
        w=$(lower "$w"); okw=0
        for c in $(choices "$1"); do [ "$c" = "$w" ] && okw=1; done
        [ "$okw" = 1 ] || bail "$2: '$w' is not one of: $(choices "$1")"
        out="${out:+$out, }$w"
    done
    printf '%s' "$out"
}
EXTRAS=$(list_ok extras EXTRAS "steam, desktop-apps, rdp") || exit $?
TOOLKITS=$(list_ok toolkits TOOLKITS "") || exit $?
NOTIFY=false; yes "$(get NOTIFY no)" && NOTIFY=true
GAMER=false;  yes "$(get GAMER_AUTOLOGIN no)" && GAMER=true
BRAND=$(get BRAND_CODE ""); nocontrol "$BRAND" BRAND_CODE
WSSID=$(get WIFI_SSID ""); WPASS=$(get WIFI_PASS ""); nocontrol "$WSSID" WIFI_SSID; nocontrol "$WPASS" WIFI_PASS
FORCEPW=no; yes "$(get FORCE_PASSWORD_CHANGE no)" && FORCEPW=yes

# A fixed address for the install and the installed system (for a reinstall that must come back on the same IP).
ipv4_ok() { # value label
    printf '%s' "$1" | grep -Eq '^[0-9]{1,3}(\.[0-9]{1,3}){3}$' || bail "$2 is not an IPv4 address: '$1'"
    printf '%s\n' "$1" | tr '.' ' ' | { read -r a b c d; for o in $a $b $c $d; do [ "$o" -le 255 ] || exit 1; done; } || bail "$2 has a part above 255: '$1'"
}
mask_of() { # prefix length -> dotted netmask
    p=$1; m=""; i=0
    while [ "$i" -lt 4 ]; do
        if [ "$p" -ge 8 ]; then o=255; p=$((p - 8)); elif [ "$p" -gt 0 ]; then o=$((256 - (1 << (8 - p)))); p=0; else o=0; fi
        m="$m${m:+.}$o"; i=$((i + 1))
    done
    printf '%s' "$m"
}
NETADDR=$(get NET_ADDRESS ""); NETGW=$(get NET_GATEWAY ""); NETDNS=$(get NET_DNS "")
NETMASK=""
if [ -n "$NETADDR" ]; then
    printf '%s' "$NETADDR" | grep -Eq '^[0-9.]+/[0-9]{1,2}$' || bail "NET_ADDRESS must look like 192.168.1.20/24: '$NETADDR'"
    ipv4_ok "${NETADDR%/*}" NET_ADDRESS
    [ "${NETADDR#*/}" -ge 8 ] && [ "${NETADDR#*/}" -le 30 ] || bail "NET_ADDRESS prefix must be from 8 to 30: '$NETADDR'"
    [ -n "$NETGW" ] || bail "NET_GATEWAY is required with NET_ADDRESS"
    ipv4_ok "$NETGW" NET_GATEWAY
    NETDNS=${NETDNS:-$NETGW}
    for d in $(printf '%s' "$NETDNS" | tr ',' ' '); do ipv4_ok "$d" NET_DNS; done
    NETDNS=$(printf '%s' "$NETDNS" | tr ',' ' ')
    NETMASK=$(mask_of "${NETADDR#*/}")
elif [ -n "$NETGW" ] || [ -n "$NETDNS" ]; then
    bail "NET_GATEWAY and NET_DNS need NET_ADDRESS"
fi

# ---- which disk ----
DISK=$(get DISK "")
[ -n "$DISK" ] || bail "DISK is required: auto, or a device such as /dev/nvme0n1"
internal_disks() {
    for d in "$SYSBLOCK"/*; do
        n=${d##*/}
        case "$n" in loop*|ram*|sr*|fd*|dm-*|md*|zram*|nbd*) continue ;; esac
        [ "$(cat "$d/removable" 2>/dev/null)" = 0 ] || continue          # USB sticks and SD cards are removable
        readlink -f "$d" 2>/dev/null | grep -q /usb && continue          # USB disks too
        [ "$n" = "$MEDIUM_DEV" ] && continue
        sz=$(cat "$d/size" 2>/dev/null || echo 0); [ "$sz" -gt 0 ] || continue
        echo "$n"
    done
}
if [ "$(lower "$DISK")" = auto ] && [ "$CHECK" = 1 ]; then
    DISK="the one internal disk (checked at install time)"
elif [ "$(lower "$DISK")" = auto ]; then
    cands=$(internal_disks); count=$(printf '%s\n' "$cands" | grep -c .)
    [ "$count" = 1 ] || bail "DISK=auto needs exactly one internal disk, found $count ($(echo $cands)); name the disk in DISK="
    DISK=/dev/$cands
else
    need "$DISK" '^/dev/[A-Za-z0-9/_.-]+$' DISK
    [ "$CHECK" = 1 ] || [ -b "$DEVROOT$DISK" ] || { [ -n "$DEVROOT" ] && [ -e "$DEVROOT$DISK" ]; } || bail "DISK $DISK does not exist"
    [ "${DISK#/dev/}" != "$MEDIUM_DEV" ] || bail "DISK $DISK is the install medium itself"
fi

# ---- a named disk that already holds data must be confirmed by its serial number ----
# (DISK=auto only works with exactly one internal disk, so nothing else can be hit.)
disk_serial() { # kernel name -> serial number, or nothing
    sn=$(tr -d ' \n' < "$SYSBLOCK/$1/device/serial" 2>/dev/null)
    if [ -z "$sn" ] && [ -z "${AOUATEOS_SYS:-}" ] && command -v udevadm >/dev/null 2>&1; then
        sn=$(udevadm info --query=property --name="/dev/$1" 2>/dev/null | sed -n 's/^ID_SERIAL_SHORT=//p' | head -n 1)
    fi
    printf '%s' "$sn"
}
disk_has_data() { # kernel name -> true when it has partitions
    for q in "$SYSBLOCK/$1/$1"*; do [ -e "$q" ] && return 0; done
    return 1
}
CONFIRM=$(get CONFIRM_SERIAL "")
if [ "$CHECK" != 1 ] && [ "$(lower "$DISK")" != auto ]; then
    tn=$(basename "$(readlink -f "$DEVROOT$DISK" 2>/dev/null)")
    if [ -d "$SYSBLOCK/$tn" ]; then
        tser=$(disk_serial "$tn")
        if [ -n "$CONFIRM" ]; then
            [ -n "$tser" ] || bail "CONFIRM_SERIAL is set but $DISK reports no serial number, so it cannot be confirmed"
            [ "$(lower "$CONFIRM")" = "$(lower "$tser")" ] \
                || bail "CONFIRM_SERIAL does not match $DISK (this disk's serial is '$tser'): wrong disk?"
        elif disk_has_data "$tn"; then
            bail "$DISK already holds data. Add CONFIRM_SERIAL=${tser:-<its serial>} to the file to confirm you mean this disk"
        fi
        for d in $(internal_disks); do
            [ "$d" = "$tn" ] || ! disk_has_data "$d" || log "note: $d also holds data and will NOT be touched"
        done
    fi
elif [ "$CHECK" = 1 ] && [ -n "$CONFIRM" ]; then
    need "$CONFIRM" '^[A-Za-z0-9_.-]{1,64}$' CONFIRM_SERIAL
fi

# ---- all good: hand the answers to the installer ----
if [ "$CHECK" = 1 ]; then
    echo "OK: would erase $DISK and install as $USERNAME_@$HOSTNAME_.$DOMAIN, desktop=$DESKTOP, kernel=$KERNEL"
    echo "    extras: ${EXTRAS:-none}; toolkits: ${TOOLKITS:-none}; after install: $AFTER${BRAND:+; branding code set}"
    [ -z "$NETADDR" ] || echo "    network: fixed address $NETADDR via $NETGW, DNS $NETDNS"
    exit 0
fi
{
    echo "d-i debian-installer/locale string $LOCALE"
    echo "d-i keyboard-configuration/xkb-keymap select $KEYMAP"
    echo "d-i netcfg/get_hostname string $HOSTNAME_"
    echo "d-i netcfg/get_domain string $DOMAIN"
    echo "d-i time/zone string $TZ_"
    echo "d-i passwd/user-fullname string $FULLNAME"
    echo "d-i passwd/username string $USERNAME_"
    if [ -n "$HASH" ]; then
        echo "d-i passwd/user-password-crypted password $HASH"
    else
        echo "d-i passwd/user-password password $PASSWORD"
        echo "d-i passwd/user-password-again password $PASSWORD"
    fi
    echo "d-i user-setup/allow-password-weak boolean true"
    echo "d-i partman-auto/disk string $DISK"
    echo "d-i partman-auto/method string regular"
    echo "d-i partman-auto/choose_recipe select atomic"
    echo "d-i partman-partitioning/confirm_write_new_label boolean true"
    echo "d-i partman/choose_partition select finish"
    echo "d-i partman/confirm boolean true"
    echo "d-i partman/confirm_nooverwrite boolean true"
    echo "d-i partman-efi/non_efi_system boolean true"
    echo "d-i grub-installer/bootdev string $DISK"
    echo "d-i finish-install/reboot_in_progress note"
    if [ -n "$NETADDR" ] && [ "$NONET" != yes ]; then
        echo "d-i netcfg/disable_autoconfig boolean true"
        echo "d-i netcfg/get_ipaddress string ${NETADDR%/*}"
        echo "d-i netcfg/get_netmask string $NETMASK"
        echo "d-i netcfg/get_gateway string $NETGW"
        echo "d-i netcfg/get_nameservers string $NETDNS"
        echo "d-i netcfg/confirm_static boolean true"
    fi
    if [ "$NONET" = yes ]; then
        # No network at all: do not stop to configure one or look for a mirror.
        echo "d-i netcfg/enable boolean false"
        echo "d-i apt-setup/use_mirror boolean false"
        echo "d-i apt-setup/no_mirror boolean true"
    fi
    [ "$AFTER" = poweroff ] && echo "d-i debian-installer/exit/poweroff boolean true"
    echo "aouateos aouateos/desktop select $DESKTOP"
    echo "aouateos aouateos/extras multiselect $EXTRAS"
    echo "aouateos aouateos/toolkits multiselect $TOOLKITS"
    echo "aouateos aouateos/gamer-autologin boolean $GAMER"
    echo "aouateos aouateos/kernel select $KERNEL"
    echo "aouateos aouateos/notify boolean $NOTIFY"
    echo "aouateos aouateos/brandcode string $BRAND"
    echo "aouateos aouateos/wifi-ssid string $WSSID"
    echo "aouateos aouateos/wifi-pass password $WPASS"
} > "$AUTODIR/aouateos-auto.sel"
chmod 600 "$AUTODIR/aouateos-auto.sel"
# The questions must exist before they can be answered.
[ "${AOUATEOS_NO_LOADTEMPLATE:-}" = 1 ] || debconf-loadtemplate aouateos "$TEMPLATES" 2>/dev/null || true
# The installer's debconf-set-selections takes the FILE as an argument (reading standard
# input does not work there: it complained "grep: : No such file or directory").
SETERR=$("$SETSEL" "$AUTODIR/aouateos-auto.sel" 2>&1) || bail "the installer rejected the answers: $SETERR"
[ -z "$SETERR" ] || log "debconf-set-selections said: $SETERR"
rm -f "$AUTODIR/aouateos-auto.sel"
# For the late_command: force a new password at first login; remember the user.
printf '%s\n' "$USERNAME_" > "$AUTODIR/aouateos-auto-user"
# The network step may already have taken a name from DHCP: the late_command writes this one.
printf '%s\n' "$HOSTNAME_" > "$AUTODIR/aouateos-auto-hostname"
[ "$FORCEPW" = yes ] && : > "$AUTODIR/aouateos-auto-chage"
"$SETONE" debconf/priority critical >/dev/null 2>&1 || true
log "unattended install: erasing $DISK, installing $DESKTOP desktop, user $USERNAME_"
# CI: report what the installer now holds for the main answers.
if [ -n "$DEBUGTTY" ]; then
    { echo "AOUATEOS-AUTO: installer holds: priority=$(debconf-get debconf/priority 2>&1) auto=$(debconf-get auto-install/enable 2>&1) locale=$(debconf-get debian-installer/locale 2>&1) desktop=$(debconf-get aouateos/desktop 2>&1) user=$(debconf-get passwd/username 2>&1) disk=$(debconf-get partman-auto/disk 2>&1)"; } > "$DEBUGTTY" 2>/dev/null
fi
exit 0
