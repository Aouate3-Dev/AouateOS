#!/usr/bin/env bash
# AouateOS updater: bring an installed machine up to the latest fixes in git
# without reinstalling. Downloads the repository, builds the AouateOS
# packages from it and installs the ones this machine already has.
#
#   sudo ./update.sh                 update from the main branch
#   sudo ./update.sh --ref NAME      use another branch, tag or commit
#   sudo ./update.sh --build-only    build the packages, don't install them
#
# Your settings are kept: files you changed under /etc are left as they are,
# and a restore point is taken first (Snapshots page, or aouateos-snapshot).
# Run it after first boot has finished.
set -euo pipefail

REPO=Aouate3-Dev/AouateOS
REF=main
BUILD_ONLY=0
while [ $# -gt 0 ]; do
    case $1 in
        --ref) REF=${2:?--ref needs a name}; shift 2 ;;
        --build-only) BUILD_ONLY=1; shift ;;
        -h|--help) sed -n '2,13p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done

say() { printf '\n==> %s\n' "$*"; }
die() { echo "update: $*" >&2; exit 1; }

[ "$(id -u)" = 0 ] || die "run this with sudo"
command -v curl >/dev/null || die "curl is needed (apt install curl)"
command -v dpkg-deb >/dev/null || die "dpkg-deb is needed"

# First boot installs packages with apt too; two at once would fight over the lock.
if systemctl is-active --quiet aouateos-firstboot.service 2>/dev/null; then
    die "first boot is still running. Wait for it to finish (sudo tail -f /var/log/aouateos-firstboot.log), then run this again."
fi

work=$(mktemp -d /var/tmp/aouateos-update.XXXXXX)
trap 'rm -rf "$work"' EXIT

say "Downloading $REPO ($REF)"
if [ -n "${AOUATEOS_UPDATE_TARBALL:-}" ]; then    # for testing: use a local archive
    cp "$AOUATEOS_UPDATE_TARBALL" "$work/src.tar.gz"
else
    retries=0
    until curl -fsSL --retry 3 -o "$work/src.tar.gz" "https://github.com/$REPO/archive/$REF.tar.gz"; do
        retries=$((retries + 1)); [ $retries -lt 3 ] || die "couldn't download the repository (is the network up?)"
        sleep 3
    done
fi
mkdir "$work/src"
tar -xzf "$work/src.tar.gz" -C "$work/src" --strip-components=1
[ -x "$work/src/packaging/build-debs.sh" ] || chmod +x "$work/src/packaging/build-debs.sh"
[ -f "$work/src/distro.conf" ] || die "this doesn't look like the AouateOS repository"

# Which AouateOS packages does this machine have?
want=()
for dir in "$work"/src/packaging/*/; do
    name=$(basename "$dir")
    [ -f "$dir/DEBIAN/control" ] || continue
    if dpkg -s "$name" >/dev/null 2>&1; then want+=("$name"); fi
done
if [ "${#want[@]}" -eq 0 ]; then
    [ "$BUILD_ONLY" = 1 ] || die "no AouateOS packages are installed here, so there is nothing to update"
    for dir in "$work"/src/packaging/*/; do [ -f "$dir/DEBIAN/control" ] && want+=("$(basename "$dir")"); done
fi
echo "packages: ${want[*]}"

# The web panel is a Go program built from source.
export DEBIAN_FRONTEND=noninteractive
if printf '%s\n' "${want[@]}" | grep -qx aouateos-panel && ! command -v go >/dev/null; then
    say "Installing Go (needed to build the web panel)"
    apt-get update -q >/dev/null
    apt-get install -y -q golang-go >/dev/null || die "couldn't install Go"
fi

say "Building packages"
(cd "$work/src" && AOUATEOS_BUILD_ID="${REF:0:12} $(date +%Y-%m-%d)" ./packaging/build-debs.sh >/dev/null) || die "the build failed"
debs=()
for n in "${want[@]}"; do
    f=$(ls "$work"/src/build/debs/"$n"_*.deb 2>/dev/null | head -n1 || true)
    [ -n "$f" ] || die "package $n wasn't built"
    debs+=("$f")
done

if [ "$BUILD_ONLY" = 1 ]; then
    mkdir -p "$PWD/aouateos-debs" && cp "${debs[@]}" "$PWD/aouateos-debs/"
    echo "Packages are in $PWD/aouateos-debs"
    exit 0
fi

if [ -x /usr/sbin/aouateos-snapshot ]; then
    say "Taking a restore point"
    /usr/sbin/aouateos-snapshot create "Before update from git ($REF)" >/dev/null 2>&1 \
        && echo "done (undo from the Snapshots page if anything goes wrong)" \
        || echo "couldn't (continuing)"
fi

# Repair first: an earlier build shipped a settings file that xfce4-power-manager
# also owns, which leaves dpkg unable to finish. Install the corrected package
# straight away (dpkg ignores apt's dependency state), then let apt finish.
say "Checking the package system"
pmxml=/etc/xdg/xfce4/xfconf/xfce-perchannel-xml/xfce4-power-manager.xml
if dpkg -S "$pmxml" 2>/dev/null | grep -q '^aouateos-desktop:'; then
    for d in "${debs[@]}"; do
        case $d in */aouateos-desktop_*) dpkg --force-confold -i "$d" >/dev/null 2>&1 || true ;; esac
    done
fi
dpkg --configure -a >/dev/null 2>&1 || true
apt-get install -y -q -f -o Dpkg::Options::=--force-confold >/dev/null 2>&1 || true

say "Installing"
apt-get update -q >/dev/null 2>&1 || true
apt-get install -y -q --reinstall \
    -o Dpkg::Options::=--force-confold -o Dpkg::Options::=--force-confdef \
    "${debs[@]}"

# Things first boot installs for a desktop that older installs don't have yet.
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s xfce4-session >/dev/null 2>&1; then
    say "Desktop extras"
    apt-get install -y -q --no-install-recommends upower xfce4-power-manager xfce4-power-manager-plugins \
        python3-gi gir1.2-gtk-3.0 blueman xfce4-pulseaudio-plugin \
        || echo "couldn't install the desktop extras (battery icon, Settings app, Bluetooth); try again later"
fi

# Login greeting (fortune said by a cow) for machines installed before it existed.
apt-get install -y -q --no-install-recommends fortune-mod fortunes-min cowsay >/dev/null 2>&1 \
    || echo "couldn't install fortune/cowsay; try again later"

# OBS Studio on desktops installed before it was part of the set.
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s xfce4-session >/dev/null 2>&1; then
    apt-get install -y -q obs-studio >/dev/null 2>&1 || echo "couldn't install OBS Studio; try again later"
fi

# Webcam viewer and the helpers voice typing needs, for desktops installed before they were added.
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s xfce4-session >/dev/null 2>&1; then
    apt-get install -y -q cheese guvcview v4l-utils xdotool libnotify-bin alsa-utils pulseaudio-utils >/dev/null 2>&1 \
        || echo "couldn't install the webcam viewer; try again later"
fi

# Extras that newer versions recommend (dark theme packages and so on).
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s xfce4-session >/dev/null 2>&1; then
    apt-get install -y -q --no-install-recommends greybird-gtk-theme gnome-themes-extra gsettings-desktop-schemas \
        || echo "couldn't install the dark theme packages; try again later"
fi

# The RFID/NFC card window needs the PC/SC Python bindings, on machines that already have the tablet kit.
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s pcscd >/dev/null 2>&1; then
    apt-get install -y -q --no-install-recommends python3-pyscard >/dev/null 2>&1 \
        || echo "couldn't install python3-pyscard (RFID window); try again later"
fi

# The Screen page of the web panel (see and control the screen from a browser) needs x11vnc and noVNC.
if dpkg -s aouateos-panel >/dev/null 2>&1; then
    apt-get install -y -q --no-install-recommends x11vnc novnc >/dev/null 2>&1 \
        || echo "couldn't install x11vnc/novnc (Screen page); try again later"
fi

# Login screen with a tile per account (LightDM desktops).
if dpkg -s aouateos-desktop >/dev/null 2>&1 && dpkg -s lightdm >/dev/null 2>&1; then
    say "Login screen"
    apt-get install -y -q --no-install-recommends slick-greeter python3-gi gir1.2-gtk-3.0 gir1.2-lightdm-1 \
        || echo "couldn't install slick-greeter; try again later"
    /usr/lib/aouateos/use-slick-greeter.sh || true
    # The PIN login screen: switch it on again when someone already has a PIN (the new files just arrived).
    if [ -s /etc/aouateos/pin-users ] && command -v aouateos-pin >/dev/null 2>&1; then
        aouateos-pin greeter on --auto >/dev/null 2>&1 || true
    fi
fi

systemctl daemon-reload || true
systemctl try-restart aouateos-panel.service 2>/dev/null || true

say "Updated to $(cat /usr/share/aouateos/version 2>/dev/null || echo AouateOS)"
echo "Restart the machine (or log out and back in on a desktop) to use everything."
