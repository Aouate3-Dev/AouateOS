#!/bin/bash
# The ISO builder wizard: answers in, settings file and build commands out (the real builds
# are replaced by stubs here).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fail=0
ok()  { echo "PASS: $*"; }
bad() { echo "FAIL: $*"; fail=1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

mkdir -p "$t/stub"
cat > "$t/stub/build" <<'S'
#!/bin/sh
echo build >> "$WIZARD_BUILD_DIR/calls"; : > "$WIZARD_BUILD_DIR/aouateos-test.iso"
S
cat > "$t/stub/repo" <<'S'
#!/bin/sh
case " $* " in *" --report "*) echo "Debian packages to bundle (before dependencies): 42"; echo "From outside Debian (need internet after the install):"; echo "  - Google Chrome"; exit 0 ;; esac
echo "repo $*" >> "$WIZARD_BUILD_DIR/calls"
out=""; while [ $# -gt 0 ]; do [ "$1" = --out ] && out=$2; shift; done
mkdir -p "$out"; : > "$out/Release"; : > "$out/Packages"
S
cat > "$t/stub/add" <<'S'
#!/bin/sh
echo "add $*" >> "$WIZARD_BUILD_DIR/calls"; for last; do :; done; : > "$last"
S
printf '#!/bin/sh\nexit 0\n' > "$t/stub/pre"
chmod +x "$t/stub/"*

wiz() { # builddir [wizard options]   (answers on stdin)
    local bd=$1; shift
    mkdir -p "$bd"
    WIZARD_BUILD_DIR="$bd" WIZARD_BUILD_ISO="$t/stub/build" WIZARD_MAKE_REPO="$t/stub/repo" \
        WIZARD_MAKE_UNATTENDED="$t/stub/add" WIZARD_PREFLIGHT="$t/stub/pre" \
        bash scripts/iso-wizard.sh "$@" >"$bd/out.log" 2>&1
}

# --- unattended ISO with offline packages, from answers ---
b=$t/a
printf '%s\n' 2 yes xfce "desktop-apps, touch" "tablet,devtools" standard \
    getac1 lan en_US.UTF-8 us America/Los_Angeles chris "Chris A" pa55word-long pa55word-long yes \
    auto ERASE no no potato "" reboot yes yes yes > "$t/in-a"
wiz "$b" < "$t/in-a"; rc=$?
[ $rc = 0 ] && ok "wizard finishes" || { bad "wizard rc=$rc: $(tail -5 "$b/out.log")"; }
c=$b/wizard.conf
first=$(grep -v '^#' "$c" | head -n1)
[ "$first" = AUTOINSTALL=yes ] && ok "AUTOINSTALL is the first setting" || bad "first setting: $first"
grep -q '^PASSWORD_HASH=\$6\$' "$c" && ! grep -q 'pa55word' "$c" && ok "password stored as a hash only" || bad "password handling"
grep -q '^ERASE_DISK=yes' "$c" && grep -q '^TOOLKITS=tablet, devtools' "$c" && grep -q '^BRAND_CODE=potato' "$c" && grep -q '^OFFLINE_INSTALL=yes' "$c" && ok "answers written" || bad "answers: $(cat "$c")"
[ "$(stat -c %a "$c")" = 600 ] && ok "settings file is private (600)" || bad "mode of settings file"
export AOUATEOS_TEMPLATES=$PWD/iso/config/includes.installer/aouateos.templates
sh iso/config/includes.installer/aouateos-autoconf.sh --check "$c" >/dev/null 2>&1 && ok "the autoinstall reader accepts the file" || bad "reader rejects: $(sh iso/config/includes.installer/aouateos-autoconf.sh --check "$c" 2>&1 | tail -1)"
calls=$b/calls
grep -q '^build' "$calls" && grep -q '^repo --desktop xfce --extras desktop-apps, touch --toolkits tablet, devtools' "$calls" && ok "built the ISO and the offline set" || bad "calls: $(cat "$calls")"
grep -q "^add --offline $b/offline-repo $b/aouateos-test.iso $c $b/aouateos-test-auto-offline.iso" "$calls" && ok "final ISO gets settings and packages" || bad "add call: $(grep '^add' "$calls")"
grep -q "Google Chrome" "$b/out.log" && ok "tells what still needs internet" || bad "no third-party notice"

# --- plain installer, nothing added ---
b=$t/b
printf '%s\n' 1 no yes | wiz "$b"; rc=$?
[ $rc = 0 ] && ! grep -q '^add' "$b/calls" && grep -q "aouateos-test.iso" "$b/out.log" && ok "mode 1 without packages: the plain ISO is the result" || bad "mode 1: rc=$rc $(cat "$b/calls" 2>&1) $(tail -3 "$b/out.log")"

# --- plain installer plus offline packages (asks what to cover) ---
b=$t/c
printf '%s\n' 1 yes kde "desktop-apps" "" standard yes | wiz "$b"; rc=$?
grep -q "^add --offline $b/offline-repo $b/aouateos-test.iso - $b/aouateos-test-offline.iso" "$b/calls" && ok "offline set without settings uses '-'" || bad "mode 1 offline: rc=$rc $(cat "$b/calls" 2>&1)"

# --- bad input is asked again; an unknown toolkit is refused ---
b=$t/d
printf '%s\n' 2 no xfce none "bogus" "none" standard "bad host!" getac2 lan en_US.UTF-8 us UTC admin Admin longenough1 longenough1 yes auto "" no no "" "" reboot no | wiz "$b" --no-build
grep -q "choose one of\|not on the list\|not valid" "$b/out.log" && ok "invalid answers are refused and asked again" || bad "no re-ask: $(cat "$b/out.log" | tail -5)"
grep -q '^HOSTNAME=getac2' "$b/wizard.conf" && ok "the corrected answer is kept" || bad "hostname"
grep -q '^ERASE_DISK=no' "$b/wizard.conf" && grep -q '^AUTOINSTALL=no' "$b/wizard.conf" && ok "no ERASE typed: disk erase stays off" || bad "erase default"

# --- running out of input never builds anything ---
b=$t/e
printf '%s\n' 2 | wiz "$b"; rc=$?
[ $rc != 0 ] && [ ! -e "$b/calls" ] && ok "ending the input stops without building" || bad "EOF: rc=$rc"

# --- saved answers are offered again ---
b=$t/f
printf '%s\n' 1 no yes | wiz "$b"
printf '%s\n' yes 1 no no | wiz "$b" --no-build
grep -q "Found saved answers" "$b/out.log" && ok "saved answers are offered on the next run" || bad "no reuse prompt"

[ "$fail" = 0 ] && echo "wizard checks ok"
exit "$fail"
