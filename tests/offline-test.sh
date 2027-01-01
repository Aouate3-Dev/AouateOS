#!/bin/bash
# Offline install: the package collector and the aouateos-offline switch.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fail=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
C="python3 scripts/offline-collect.py"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

# --- collector ---
x=$($C --desktop xfce --extras "rdp touch" --toolkits "")
kde=$($C --desktop kde --extras "")
case "$x" in *" xfce4"*) ok "xfce choice lists xfce packages" ;; *) bad "xfce packages missing" ;; esac
if grep -qE '^[RN] (kde-plasma-desktop|sddm|kwin-x11)$' <<<"$x"; then bad "xfce list contains KDE packages"; else ok "xfce list has no KDE desktop packages"; fi
case "$kde" in *kde-plasma-desktop*) ok "kde choice lists plasma" ;; *) bad "kde packages missing" ;; esac
if grep -qE '^[RN] (xfce4|mate-polkit|lightdm)$' <<<"$kde"; then bad "kde list contains XFCE packages"; else ok "kde list has no XFCE packages"; fi
case "$x" in *" xrdp"*) ok "extra rdp adds xrdp" ;; *) bad "rdp packages missing" ;; esac
[ -z "$($C --desktop none --extras "rdp touch steam")" ] && ok "headless install with desktop extras bundles nothing extra" || bad "desktop extras leaked into a headless list"
case "$($C --desktop none --toolkits netmon)" in *nmap*) ok "toolkit packages are found" ;; *) bad "netmon toolkit" ;; esac
a=$($C --desktop none --toolkits automotive)
case "$a" in *python3-can*) ok "toolkit's own packages found" ;; *) bad "automotive packages" ;; esac
case "$a" in *" wine"*|*fonts-wine*) ok "toolkit that installs another toolkit pulls that one in" ;; *) bad "nested toolkit (windows) not followed" ;; esac
case "$($C --desktop none --toolkits tablet)" in *modemmanager*) ok "tablet toolkit packages found" ;; *) bad "tablet packages" ;; esac
# every name is a plain package name, flagged R or N, with no shell leftovers
bad_lines=$($C --desktop kde --extras "desktop-apps rdp touch steam sunshine headless nvidia" \
    --toolkits "$(sed -n '/^Template: aouateos\/toolkits$/,/^$/p' iso/config/includes.installer/aouateos.templates | sed -n 's/^Choices-C: //p' | tr -d ' ' | tr ',' ' ')" \
    | grep -vE '^[RN] [a-z0-9][a-z0-9+.-]*(:[a-z0-9]+)?$' || true)
[ -z "$bad_lines" ] && ok "all collected names are clean package names (every toolkit, extra and desktop)" || bad "odd lines: $bad_lines"
$C --desktop gnome >/dev/null 2>&1 && bad "unknown desktop accepted" || ok "unknown desktop refused"
tp=$($C --desktop xfce --extras "sunshine" --toolkits "vscode adminutils" --kernel xanmod --third-party)
case "$tp" in *Chrome*Sunshine*|*Sunshine*Chrome*) ok "non-Debian items are reported" ;; *) bad "third-party report: $tp" ;; esac
case "$tp" in *XanMod*) ok "XanMod reported as needing internet" ;; *) bad "xanmod not reported" ;; esac
[ -z "$($C --desktop none --extras "" --toolkits "" --third-party)" ] && ok "headless minimal install needs nothing from outside Debian" || bad "false third-party report"

# --- report mode needs no network ---
r=$(scripts/make-offline-repo.sh --desktop xfce --extras "desktop-apps" --toolkits "pentest" --report 2>&1)
case "$r" in *"Debian packages to bundle"*"Google Chrome"*) ok "--report works offline" ;; *) bad "--report: $r" ;; esac

# --- the switch ---
S=$PWD/packaging/aouateos-base/usr/sbin/aouateos-offline
R=$t/root
mkdir -p "$R/etc/apt/sources.list.d" "$R/etc/aouateos" "$R/var/lib/aouateos/offline/repo" "$R/var/lib/apt/lists"
echo "deb http://deb.debian.org/debian trixie main" > "$R/etc/apt/sources.list"
printf 'Types: deb\nURIs: https://example.org/x\n' > "$R/etc/apt/sources.list.d/extra.sources"
: > "$R/var/lib/apt/lists/deb.debian.org_Packages"
export AOUATEOS_ROOT=$R
bash "$S" on >/dev/null 2>&1 && bad "turned on without a repository" || ok "refuses without a repository"
: > "$R/var/lib/aouateos/offline/repo/Packages"; : > "$R/var/lib/aouateos/offline/repo/Release"; : > "$R/var/lib/aouateos/offline/repo/a.deb"
echo "outside Debian: Google Chrome" > "$R/var/lib/aouateos/offline/repo/NOT-BUNDLED.txt"
bash "$S" on >/dev/null 2>&1 && ok "on" || bad "on failed"
[ -e "$R/etc/aouateos/offline" ] && ok "flag set" || bad "no flag"
[ "$(ls "$R/etc/apt/sources.list.d")" = aouateos-offline.sources ] && [ ! -s "$R/etc/apt/sources.list" ] && ok "other sources set aside, only the local one left" || bad "sources: $(ls "$R/etc/apt/sources.list.d")"
grep -q '^URIs: file:///var/lib/aouateos/offline/repo' "$R/etc/apt/sources.list.d/aouateos-offline.sources" && grep -q '^Suites: \./' "$R/etc/apt/sources.list.d/aouateos-offline.sources" && ok "local source points at the repo" || bad "local source"
[ ! -e "$R/var/lib/apt/lists/deb.debian.org_Packages" ] && ok "old package lists dropped" || bad "lists kept"
st=$(bash "$S" status)
case "$st" in *offline=yes*packages=1*) ok "status" ;; *) bad "status: $st" ;; esac
bash "$S" on 2>&1 | grep -q "already on" && ok "second 'on' changes nothing" || bad "on twice"
bash "$S" off >/dev/null 2>&1 && ok "off" || bad "off failed"
grep -q 'deb.debian.org' "$R/etc/apt/sources.list" && [ -f "$R/etc/apt/sources.list.d/extra.sources" ] && [ ! -e "$R/etc/apt/sources.list.d/aouateos-offline.sources" ] && ok "original sources restored exactly" || bad "restore: $(ls "$R/etc/apt/sources.list.d")"
[ ! -e "$R/etc/aouateos/offline" ] && [ ! -d "$R/var/lib/aouateos/offline/repo" ] && ok "flag and local copy removed" || bad "leftovers"
grep -q Chrome "$R/var/lib/aouateos/offline/not-bundled.txt" && ok "list of what still needs internet is kept" || bad "not-bundled list"
bash "$S" off 2>&1 | grep -q "not on" && ok "off when not on is harmless" || bad "off twice"
# a machine whose only "Debian" source is backports still gets the normal sources
R2=$(mktemp -d); mkdir -p "$R2/etc/apt/sources.list.d"
printf 'Types: deb\nURIs: http://deb.debian.org/debian\nSuites: trixie-backports\nComponents: main\n' > "$R2/etc/apt/sources.list.d/aouateos-backports.sources"
AOUATEOS_ROOT=$R2 bash "$S" sources >/dev/null 2>&1
grep -q '^Suites: trixie trixie-updates' "$R2/etc/apt/sources.list.d/debian.sources" 2>/dev/null && ok "backports alone do not count as a Debian source" || bad "backports-only repair"
AOUATEOS_ROOT=$R2 bash "$S" sources 2>&1 | grep -q wrote && bad "sources written twice" || ok "sources left alone once present"
rm -rf "$R2"
unset AOUATEOS_ROOT

# --- the installer copies the repository and the first-boot runner leaves the mode afterwards ---
grep -q '/cdrom/aouateos-offline' iso/config/includes.installer/aouateos-choices.sh && grep -q 'aouateos-offline on' iso/config/includes.installer/aouateos-choices.sh && ok "installer copies the repository and turns the mode on" || bad "choices.sh"
grep -q 'aouateos-offline off' packaging/aouateos-base/usr/lib/aouateos/firstboot.d/98-offline-off.sh && ok "first boot leaves offline mode" || bad "98 step"
grep -q '/etc/aouateos/offline' packaging/aouateos-base/usr/lib/aouateos/lib.sh && ok "wait_online does not wait for a network in offline mode" || bad "wait_online"
grep -q '/etc/aouateos/offline' packaging/aouateos-base/usr/sbin/aouateos-firstboot && ok "first-boot runner keeps the offline source" || bad "firstboot sources"

[ "$fail" = 0 ] && echo "offline checks ok"
exit "$fail"
