#!/usr/bin/env bash
# The package builder keeps the executable bit of files that are executable in git, and the login screen's
# launcher files are: without it LightDM can't start the PIN login screen (it failed silently once).
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
fail=0
grep -q 'was_exec' packaging/build-debs.sh && echo "  PASS  builder keeps the executable bit" || { echo "  FAIL  builder drops the executable bit"; fail=1; }
for f in packaging/aouateos-desktop/usr/lib/aouateos/greeter/greeter-wrap packaging/aouateos-desktop/usr/lib/aouateos/greeter/aouateos-greeter.py packaging/aouateos-desktop/usr/lib/aouateos/greeter/rescue.sh; do
    [ "$(git ls-files -s -- "$f" | cut -d' ' -f1)" = 100755 ] && echo "  PASS  executable in git: ${f##*/}" || { echo "  FAIL  not executable in git: $f"; fail=1; }
done
# what the builder does, on a copy of the greeter dir
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
cp -a packaging/aouateos-desktop/usr/lib/aouateos/greeter "$t/g"
mapfile -t was_exec < <(cd "$t" && find . -type f -perm /111)
find "$t" -type f -exec chmod 0644 {} +
for exe in "${was_exec[@]}"; do chmod 0755 "$t/$exe"; done
[ -x "$t/g/greeter-wrap" ] && [ -x "$t/g/rescue.sh" ] && echo "  PASS  launcher stays executable through the builder's permission reset" || { echo "  FAIL  launcher lost its x bit"; fail=1; }
exit $fail
