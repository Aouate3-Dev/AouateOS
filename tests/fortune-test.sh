#!/usr/bin/env bash
# The login greeting: runs in interactive shells only, once, and can be switched off.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/etc/profile.d/aouateos-fortune.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/home"
printf '#!/bin/sh\necho "a wise saying"\n' > "$T/bin/fortune"
printf '#!/bin/sh\necho "COW says: $(cat)"\n' > "$T/bin/cowsay"
chmod +x "$T/bin/fortune" "$T/bin/cowsay"
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
run() { env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" "$@" sh -c ". '$S'" 2>&1; }
# shellcheck disable=SC2016  # the checks are eval-ed
chk "interactive shell gets the cow" '[ "$(env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" bash --norc -ic ". $S" 2>/dev/null)" = "COW says: a wise saying" ]'
chk "non-interactive shell stays quiet" '[ -z "$(run)" ]'
touch "$T/home/.nofortune"
chk "opt-out file silences it" '[ -z "$(env -i PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" bash --norc -ic ". $S" 2>/dev/null)" ]'
rm "$T/home/.nofortune"
chk "shown once per login" '[ -z "$(env -i AOUATEOS_FORTUNE_SHOWN=1 PATH="$T/bin:/usr/bin:/bin" HOME="$T/home" bash --norc -ic ". $S" 2>/dev/null)" ]'
chk "missing cowsay is harmless" '[ -z "$(env -i PATH="/usr/bin:/bin" HOME="$T/home" bash --norc -ic ". $S" 2>/dev/null | grep -i "not found")" ]'
exit $fail
