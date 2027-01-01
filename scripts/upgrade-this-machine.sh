#!/bin/bash
# Bring an already-installed AouateOS machine up to the latest features on `main`:
# web panel fixes, the update notifier icon, the touch kit (keyboard button, long-press
# right-click) and whatever else was added since it was installed.
#
#   curl -fsSL https://raw.githubusercontent.com/Aouate3-Dev/AouateOS/main/scripts/upgrade-this-machine.sh | sudo bash
#
# It takes a restore point first, follows the `main` channel (unsigned, for test machines),
# installs the latest commit, then runs the first-boot steps this machine hasn't seen yet.
set -uo pipefail

say() { printf '\n== %s\n' "$*"; }
die() { echo "upgrade: $*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "run as root:  curl -fsSL <url> | sudo bash"
command -v aouateos-autoupdate >/dev/null 2>&1 || die "this isn't an AouateOS install (no aouateos-autoupdate)"
command -v git >/dev/null 2>&1 || { apt-get update -q >/dev/null 2>&1; apt-get install -y -q git >/dev/null 2>&1 || die "couldn't install git"; }

say "Checking the Debian package sources"
# Some early installs ended up with no Debian source at all (only backports and vendor repos), so
# packages like python3-evdev could not be found. Write the standard ones when they are missing.
has_main=0
for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.list /etc/apt/sources.list.d/*.sources; do
    [ -f "$f" ] || continue
    if grep -hsE '^(Suites:|deb )' "$f" | grep -vE 'backports' | grep -qE '(^|[ :])(trixie|stable)([ ]|$)'; then has_main=1; fi
done
if [ "$has_main" = 0 ]; then
    key=/usr/share/keyrings/debian-archive-keyring.pgp
    [ -e "$key" ] || key=/usr/share/keyrings/debian-archive-keyring.gpg
    cat > /etc/apt/sources.list.d/debian.sources <<DEB
Types: deb
URIs: http://deb.debian.org/debian
Suites: trixie trixie-updates
Components: main contrib non-free non-free-firmware
Signed-By: $key

Types: deb
URIs: http://security.debian.org/debian-security
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: $key
DEB
    echo "no Debian source was set up: wrote /etc/apt/sources.list.d/debian.sources"
fi
apt-get update -q >/dev/null 2>&1 || echo "(couldn't refresh the package lists; continuing)"

say "Following the main channel (every commit, no signature check: test machines only)"
aouateos-autoupdate channel main || die "couldn't set the channel"

say "Installing the latest version (a restore point is taken first)"
aouateos-autoupdate now || die "the update failed; see above. Nothing else was changed."

say "Running first-boot steps added since this machine was installed"
# The touch kit only turns itself on when its step runs again.
rm -f /var/lib/aouateos/firstboot/64-touch.done
if command -v aouateos-firstboot >/dev/null 2>&1; then
    aouateos-firstboot || echo "some first-boot steps reported problems; see /var/log/aouateos-firstboot.log"
fi

say "Done"
echo "Version now: $(aouateos-autoupdate status | sed -n 's/^installed: *//p')"
echo
echo "Log out and back in (or restart) to get the update icon in the panel; it appears"
echo "about 90 seconds after login. The web panel is already updated."
