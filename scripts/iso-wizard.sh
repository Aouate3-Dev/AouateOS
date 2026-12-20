#!/usr/bin/env bash
# AouateOS ISO builder wizard: answer questions, get an ISO.
#
#   scripts/iso-wizard.sh                 ask everything, then build
#   scripts/iso-wizard.sh --no-build      only write the settings file (build/wizard.conf)
#   scripts/iso-wizard.sh --iso FILE      add your settings to an ISO you already built
#   scripts/iso-wizard.sh --conf FILE     start from a saved settings file (default build/wizard.conf)
#
# What it can make:
#   1. the normal installer ISO (asks its questions when you install)
#   2. an unattended ISO: your answers are on it and it installs by itself (or from a menu entry)
#   3. either of those with an OFFLINE package set: every Debian package your choices need is
#      downloaded now and put on the ISO, so the install needs no internet
# Answers are saved to build/wizard.conf, so the next run only asks what you want to change.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
BUILD=${WIZARD_BUILD_DIR:-$ROOT/build}
SAVED=$BUILD/wizard.conf
TEMPLATES=$ROOT/iso/config/includes.installer/aouateos.templates
MAKE_ISO_CMD=${WIZARD_BUILD_ISO:-$ROOT/scripts/build-iso.sh}
MAKE_REPO_CMD=${WIZARD_MAKE_REPO:-$ROOT/scripts/make-offline-repo.sh}
ADD_CMD=${WIZARD_MAKE_UNATTENDED:-$ROOT/scripts/make-unattended-iso.sh}
PREFLIGHT_CMD=${WIZARD_PREFLIGHT:-$ROOT/scripts/check-build-env.sh}
CHECK_CMD=${WIZARD_AUTOCONF:-$ROOT/iso/config/includes.installer/aouateos-autoconf.sh}

NOBUILD=0 USE_ISO="" CONF_IN=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-build) NOBUILD=1; shift ;;
        --iso) USE_ISO=${2:?--iso needs a file}; shift 2 ;;
        --conf) CONF_IN=${2:?--conf needs a file}; shift 2 ;;
        -h|--help) sed -n 2,14p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

if [ -t 1 ]; then B=$'\e[1m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'; else B=; Y=; R=; N=; fi
say()  { printf '%s\n' "$*" >&2; }
head_() { printf '\n%s== %s ==%s\n' "$B" "$1" "$N" >&2; }
warn() { printf '%s%s%s\n' "$Y" "$*" "$N" >&2; }
die()  { printf '%s%s%s\n' "$R" "$*" "$N" >&2; exit 1; }
lower() { printf '%s' "$1" | tr 'A-Z' 'a-z'; }

# ---- answers -------------------------------------------------------------------------
MODE=2                       # 1 normal installer, 2 unattended
AUTOINSTALL=no ERASE_DISK=no DISK=auto
HOSTNAME_=aouateos DOMAIN=lan LOCALE=en_US.UTF-8 KEYMAP=us TIMEZONE=UTC
USERNAME_=admin FULLNAME=Administrator PASSWORD="" PASSWORD_HASH="" FORCE_PASSWORD_CHANGE=yes
DESKTOP=xfce EXTRAS="desktop-apps, rdp, touch" TOOLKITS="" KERNEL=standard GAMER_AUTOLOGIN=no NOTIFY=no
BRAND_CODE="" WIFI_SSID="" WIFI_PASS="" OFFLINE_INSTALL=no AFTER_INSTALL=reboot
BUNDLE=no                    # put the packages on the ISO
[ -r /etc/timezone ] && TIMEZONE=$(head -n1 /etc/timezone)

get() { sed -e 's/\r$//' "$1" | sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" | tail -n1 | sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/'; }
load() { # file
    local v
    v=$(get "$1" WIZ_MODE); [ -z "$v" ] || MODE=$v
    v=$(get "$1" WIZ_BUNDLE); [ -z "$v" ] || BUNDLE=$v
    local pair k name
    for pair in AUTOINSTALL:AUTOINSTALL ERASE_DISK:ERASE_DISK DISK:DISK HOSTNAME:HOSTNAME_ DOMAIN:DOMAIN LOCALE:LOCALE \
                KEYMAP:KEYMAP TIMEZONE:TIMEZONE USERNAME:USERNAME_ FULLNAME:FULLNAME PASSWORD:PASSWORD PASSWORD_HASH:PASSWORD_HASH \
                FORCE_PASSWORD_CHANGE:FORCE_PASSWORD_CHANGE DESKTOP:DESKTOP EXTRAS:EXTRAS TOOLKITS:TOOLKITS KERNEL:KERNEL \
                GAMER_AUTOLOGIN:GAMER_AUTOLOGIN NOTIFY:NOTIFY BRAND_CODE:BRAND_CODE WIFI_SSID:WIFI_SSID WIFI_PASS:WIFI_PASS \
                OFFLINE_INSTALL:OFFLINE_INSTALL AFTER_INSTALL:AFTER_INSTALL; do
        k=${pair%%:*}; name=${pair##*:}
        if grep -Eq "^[[:space:]]*${k}[[:space:]]*=" "$1"; then printf -v "$name" '%s' "$(get "$1" "$k")"; fi
    done
}

# ---- asking ----------------------------------------------------------------------------
EOF_SEEN=0 changepw="" go=""
readline() { # prompt default -> REPLY
    local ans=""
    printf '%s [%s]: ' "$1" "${2:-}" >&2
    IFS= read -r ans || EOF_SEEN=1
    [ "$EOF_SEEN" = 0 ] || printf '\n' >&2
    REPLY=${ans:-${2:-}}
}
ask() { # var prompt default [regex] [hint]
    local var=$1
    while :; do
        readline "$2" "$3"
        if [ -z "${4:-}" ] || [[ $REPLY =~ $4 ]]; then printf -v "$var" '%s' "$REPLY"; return; fi
        warn "  not valid${5:+: $5}"
        [ "$EOF_SEEN" = 0 ] || die "no more input and the default is not valid"
    done
}
yesno() { # var prompt default(yes|no)
    local var=$1
    while :; do
        readline "$2 (yes/no)" "$3"
        case "$(lower "$REPLY")" in y|yes|true|on|1) printf -v "$var" yes; return ;; n|no|false|off|0) printf -v "$var" no; return ;; esac
        warn "  please answer yes or no"
        [ "$EOF_SEEN" = 0 ] || die "no more input"
    done
}
choices() { sed -n "/^Template: aouateos\\/$1\$/,/^\$/p" "$TEMPLATES" | sed -n 's/^Choices-C: //p' | tr -d ' ' | tr ',' ' '; }
pick_one() { # var prompt default list...
    local var=$1 prompt=$2 def=$3; shift 3
    while :; do
        readline "$prompt ($*)" "$def"
        local w; w=$(lower "$REPLY")
        for c in "$@"; do [ "$c" = "$w" ] && { printf -v "$var" '%s' "$w"; return; }; done
        warn "  choose one of: $*"
        [ "$EOF_SEEN" = 0 ] || die "no more input"
    done
}
pick_many() { # var prompt default listname   (names or numbers, "none" for nothing)
    local var=$1 prompt=$2 def=$3 list; list=$(choices "$4")
    local -a items; read -ra items <<<"$list"
    local i=1
    say "  $prompt"
    for c in "${items[@]}"; do printf '    %2d) %s\n' "$i" "$c" >&2; i=$((i + 1)); done
    while :; do
        readline "  numbers or names, separated by commas, or 'none'" "$def"
        local out="" bad=0 w
        if [ "$(lower "$REPLY")" != none ]; then
            for w in $(printf '%s' "$REPLY" | tr ',' ' '); do
                w=$(lower "$w")
                if [[ $w =~ ^[0-9]+$ ]] && [ "$w" -ge 1 ] && [ "$w" -le "${#items[@]}" ]; then w=${items[$((w - 1))]}; fi
                local ok=0; for c in "${items[@]}"; do [ "$c" = "$w" ] && ok=1; done
                if [ "$ok" = 0 ]; then warn "  '$w' is not on the list"; bad=1; break; fi
                case ", $out, " in *", $w, "*) ;; *) out="${out:+$out, }$w" ;; esac
            done
        fi
        if [ "$bad" = 0 ]; then printf -v "$var" '%s' "$out"; return; fi
        [ "$EOF_SEEN" = 0 ] || die "no more input"
    done
}
ask_password() {
    local p1 p2
    while :; do
        printf '  password for %s: ' "$USERNAME_" >&2; IFS= read -rs p1 || EOF_SEEN=1; printf '\n' >&2
        printf '  again: ' >&2; IFS= read -rs p2 || EOF_SEEN=1; printf '\n' >&2
        if [ -z "$p1" ]; then warn "  a password is needed"
        elif [ "$p1" != "$p2" ]; then warn "  they do not match"
        elif LC_ALL=C grep -q '[[:cntrl:]]' <<<"$p1"; then warn "  no control characters, please"
        else break; fi
        [ "$EOF_SEEN" = 0 ] || die "no more input"
    done
    [ "${#p1}" -ge 8 ] || warn "  (that is a short password)"
    if command -v openssl >/dev/null 2>&1; then
        # The hash goes into the settings file, never the password itself.
        PASSWORD_HASH=$(printf '%s' "$p1" | openssl passwd -6 -stdin)
        PASSWORD=""
    else
        case "$p1" in " "*|*" "|\"*|\'*) die "without openssl the password cannot start or end with a space or quote" ;; esac
        warn "  openssl is not installed, so the password is stored as text in the settings file."
        PASSWORD=$p1; PASSWORD_HASH=""
    fi
}

# ---- the conversation ----------------------------------------------------------------------
mkdir -p "$BUILD"
[ -n "$CONF_IN" ] || { [ -f "$SAVED" ] && CONF_IN=$SAVED; }
reuse=no
if [ -n "$CONF_IN" ] && [ -f "$CONF_IN" ]; then
    say "${B}AouateOS ISO builder${N}"
    yesno reuse "Found saved answers ($CONF_IN). Start from them?" yes
    if [ "$reuse" = yes ]; then load "$CONF_IN"; fi
else
    say "${B}AouateOS ISO builder${N}"
fi

if [ "$NOBUILD" = 0 ] && [ -z "$USE_ISO" ]; then
    head_ "Checking this computer"
    "$PREFLIGHT_CMD" || die "Fix the problems above first (scripts/check-build-env.sh --fix installs missing packages)."
fi

head_ "What kind of ISO?"
say "  1) the normal installer: it asks its questions when you install"
say "  2) an unattended installer: your answers are built in and it installs by itself"
pick_one MODE "choice" "$MODE" 1 2
yesno BUNDLE "Put all the Debian packages on the ISO, so the install needs no internet (offline install)?" "$BUNDLE"

if [ "$MODE" = 2 ] || [ "$BUNDLE" = yes ]; then
    head_ "Software"
    [ "$MODE" = 2 ] || say "  (the offline package set has to cover everything someone might pick at install time)"
    pick_one DESKTOP "desktop" "$DESKTOP" xfce kde cinnamon none
    pick_many EXTRAS "extras:" "$EXTRAS" extras
    pick_many TOOLKITS "toolkits:" "$TOOLKITS" toolkits
    pick_one KERNEL "kernel" "$KERNEL" standard xanmod
fi

if [ "$MODE" = 2 ]; then
    head_ "The machine"
    ask HOSTNAME_ "host name" "$HOSTNAME_" '^[A-Za-z0-9][A-Za-z0-9-]{0,62}$' "letters, digits, dashes"
    ask DOMAIN "domain" "$DOMAIN" '^[A-Za-z0-9][A-Za-z0-9.-]{0,62}$'
    ask LOCALE "language/locale" "$LOCALE" '^[a-z]{2,3}_[A-Z]{2}(\.UTF-8)?$' "like en_US.UTF-8"
    ask KEYMAP "keyboard layout" "$KEYMAP" '^[a-z0-9_-]{1,20}$' "like us, gb, de"
    ask TIMEZONE "time zone" "$TIMEZONE" '^[A-Za-z_]+(/[A-Za-z0-9_+-]+){0,2}$' "like America/Los_Angeles"

    head_ "The administrator account"
    ask USERNAME_ "user name" "$USERNAME_" '^[a-z][a-z0-9_-]{0,31}$' "lowercase letters, digits, - and _"
    [ "$USERNAME_" != root ] || die "not root: the admin account uses sudo"
    ask FULLNAME "full name" "$FULLNAME" '^[^[:cntrl:]]+$'
    if [ -n "$PASSWORD_HASH$PASSWORD" ]; then
        yesno changepw "Keep the saved password?" yes
        [ "$changepw" = yes ] || ask_password
    else
        ask_password
    fi
    yesno FORCE_PASSWORD_CHANGE "Make the user choose a new password at first login?" "$FORCE_PASSWORD_CHANGE"

    head_ "The disk"
    warn "  The install ERASES the whole disk it uses."
    ask DISK "disk (auto = the one internal disk, refused if there are several; or /dev/nvme0n1, /dev/sda...)" "$DISK" '^(auto|/dev/[A-Za-z0-9/_.-]+)$'
    if [ "$ERASE_DISK" = yes ]; then readline "  still OK to erase it? (yes/no)" yes; else readline "  type ERASE to confirm that the disk may be erased" ""; fi
    case "$REPLY" in ERASE|yes|YES) ERASE_DISK=yes ;; *) ERASE_DISK=no; warn "  Not confirmed: the installer will ask normally instead of installing by itself." ;; esac

    head_ "More"
    yesno GAMER_AUTOLOGIN "Automatic gaming login (gamer account)?" "$GAMER_AUTOLOGIN"
    yesno NOTIFY "Alerts (ntfy/e-mail notifications)?" "$NOTIFY"
    ask BRAND_CODE "branding code (empty for AouateOS)" "$BRAND_CODE" '^[^[:cntrl:]]*$'
    ask WIFI_SSID "Wi-Fi network to join at first boot (empty for none)" "$WIFI_SSID" '^[^[:cntrl:]]*$'
    [ -z "$WIFI_SSID" ] || ask WIFI_PASS "Wi-Fi password" "$WIFI_PASS" '^[^[:cntrl:]]*$'
    pick_one AFTER_INSTALL "when it is done" "$AFTER_INSTALL" reboot poweroff
    if [ "$BUNDLE" = yes ]; then
        yesno OFFLINE_INSTALL "Will the machine have NO network during the install itself?" "$OFFLINE_INSTALL"
    else
        OFFLINE_INSTALL=no
    fi
    head_ "Start by itself?"
    say "  yes: 5 seconds after boot the install starts and erases the disk, nobody has to press anything."
    say "  no:  the boot menu has an 'unattended install' entry you pick yourself (safer for a stick you keep)."
    yesno AUTOINSTALL "Start the install automatically?" "$AUTOINSTALL"
fi

# ---- write the settings file ----------------------------------------------------------------
write_conf() { # file
    {
        echo "# Written by scripts/iso-wizard.sh"
        echo "AUTOINSTALL=$AUTOINSTALL"
        echo "ERASE_DISK=$ERASE_DISK"
        echo "DISK=$DISK"
        echo "HOSTNAME=$HOSTNAME_"
        echo "DOMAIN=$DOMAIN"
        echo "LOCALE=$LOCALE"
        echo "KEYMAP=$KEYMAP"
        echo "TIMEZONE=$TIMEZONE"
        echo "USERNAME=$USERNAME_"
        echo "FULLNAME=$FULLNAME"
        echo "PASSWORD=$PASSWORD"
        echo "PASSWORD_HASH=$PASSWORD_HASH"
        echo "FORCE_PASSWORD_CHANGE=$FORCE_PASSWORD_CHANGE"
        echo "DESKTOP=$DESKTOP"
        echo "EXTRAS=$EXTRAS"
        echo "TOOLKITS=$TOOLKITS"
        echo "KERNEL=$KERNEL"
        echo "GAMER_AUTOLOGIN=$GAMER_AUTOLOGIN"
        echo "NOTIFY=$NOTIFY"
        echo "BRAND_CODE=$BRAND_CODE"
        echo "WIFI_SSID=$WIFI_SSID"
        echo "WIFI_PASS=$WIFI_PASS"
        echo "OFFLINE_INSTALL=$OFFLINE_INSTALL"
        echo "AFTER_INSTALL=$AFTER_INSTALL"
        echo "WIZ_MODE=$MODE"
        echo "WIZ_BUNDLE=$BUNDLE"
    } > "$1"
    chmod 600 "$1"
}
write_conf "$SAVED"

# ---- check it, show it ---------------------------------------------------------------------
if [ "$MODE" = 2 ]; then
    AOUATEOS_TEMPLATES=$TEMPLATES sh "$CHECK_CMD" --check "$SAVED" >&2 || {
        warn "The answers are not usable as they are (see above). Run the wizard again and fix them."
        warn "Saved so far: $SAVED"
        exit 1
    }
fi
head_ "Summary"
if [ "$MODE" = 1 ]; then say "  ISO: the normal installer (asks its questions during the install)"; else
    say "  ISO: unattended; host $HOSTNAME_, user $USERNAME_, disk $DISK"
    say "  desktop $DESKTOP, kernel $KERNEL"
    say "  extras: ${EXTRAS:-none}"
    say "  toolkits: ${TOOLKITS:-none}"
    [ -z "$BRAND_CODE" ] || say "  branding code set"
    if [ "$AUTOINSTALL" = yes ] && [ "$ERASE_DISK" = yes ]; then warn "  STARTS BY ITSELF and ERASES the disk. Keep this ISO/stick away from other computers."; fi
fi
if [ "$BUNDLE" = yes ]; then
    say "  offline package set: yes ($("$MAKE_REPO_CMD" --desktop "$DESKTOP" --extras "$EXTRAS" --toolkits "$TOOLKITS" --kernel "$KERNEL" --report 2>/dev/null | head -n1))"
    "$MAKE_REPO_CMD" --desktop "$DESKTOP" --extras "$EXTRAS" --toolkits "$TOOLKITS" --kernel "$KERNEL" --report 2>/dev/null | sed 1d >&2 || true
    warn "  The ISO gets much bigger (a few GB; KDE and big toolkits more): use a 16 GB or larger USB stick."
fi
say "  settings saved in $SAVED"
if [ "$NOBUILD" = 1 ]; then say "Done (--no-build): nothing was built."; exit 0; fi
yesno go "Build now?" yes
[ "$go" = yes ] || { say "Not building. Run this again later; your answers are saved."; exit 0; }

# ---- build ---------------------------------------------------------------------------------
newest_iso() { # newest ISO that this wizard did not make itself
    local f best="" t bt=0
    for f in "$BUILD"/*.iso; do
        [ -f "$f" ] || continue
        case "$f" in *-auto.iso|*-offline.iso) continue ;; esac
        t=$(stat -c %Y "$f"); [ "$t" -gt "$bt" ] && { best=$f; bt=$t; }
    done
    [ -z "$best" ] || echo "$best"
}
base_iso=$USE_ISO
if [ -z "$base_iso" ]; then
    existing=$(newest_iso)
    use_existing=no
    if [ -n "$existing" ]; then
        age_h=$(( ($(date +%s) - $(stat -c %Y "$existing")) / 3600 ))
        say "An ISO is already built: $(basename "$existing") (${age_h} hours old)"
        [ "$BUNDLE" != yes ] || [ "$age_h" -lt 24 ] || warn "  An offline set must match the ISO's package versions: rebuilding is safer."
        yesno use_existing "Use it instead of building a new one?" "$([ "$age_h" -lt 24 ] && echo yes || echo no)"
    fi
    if [ "$use_existing" = yes ]; then base_iso=$existing; else
        head_ "Building the ISO (about 30-60 minutes)"
        "$MAKE_ISO_CMD" || die "the ISO build failed (see above)"
        base_iso=$(newest_iso)
    fi
fi
[ -f "$base_iso" ] || die "no ISO to work with"

repo_args=()
if [ "$BUNDLE" = yes ]; then
    head_ "Downloading the offline packages"
    "$MAKE_REPO_CMD" --desktop "$DESKTOP" --extras "$EXTRAS" --toolkits "$TOOLKITS" --kernel "$KERNEL" --out "$BUILD/offline-repo" \
        || die "downloading the packages failed (see above)"
    repo_args=(--offline "$BUILD/offline-repo")
fi

final=$base_iso
if [ "$MODE" = 2 ] || [ "$BUNDLE" = yes ]; then
    head_ "Adding your settings and packages to the ISO"
    tag=""
    [ "$MODE" = 2 ] && tag="auto"
    [ "$BUNDLE" = yes ] && tag="${tag:+$tag-}offline"
    final="${base_iso%.iso}-$tag.iso"
    conf_arg=-; [ "$MODE" = 2 ] && conf_arg=$SAVED
    "$ADD_CMD" "${repo_args[@]}" "$base_iso" "$conf_arg" "$final" || die "could not write the final ISO (see above)"
fi

head_ "Finished"
say "  $final"
if [ -f "$final" ]; then say "  size: $(du -h "$final" | cut -f1)"; fi
grep -qi microsoft /proc/version 2>/dev/null && command -v wslpath >/dev/null && say "  in Windows: $(wslpath -w "$final")   (write it to a USB stick with Rufus or balenaEtcher)"
say "  on Linux:   lsblk   (find the stick), then:  sudo dd if=\"$final\" of=/dev/sdX bs=4M status=progress conv=fsync"
say "              (replace /dev/sdX with the STICK; the wrong one destroys that disk)"
if [ "$MODE" = 2 ] && [ "$AUTOINSTALL" = yes ]; then warn "  This ISO erases a disk by itself when booted."; fi
