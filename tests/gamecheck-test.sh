#!/bin/bash
# aouateos-gamecheck always finishes with status 0 and prints its sections, even with tools missing.
set -uo pipefail
cd "$(dirname "$0")/.." || exit 1
out=$(PATH=/usr/bin:/bin packaging/aouateos-desktop/usr/bin/aouateos-gamecheck 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL exit $rc"; exit 1; }
grep -q "^Gaming check" <<<"$out" || { echo "FAIL no header"; exit 1; }
grep -q "Anti-cheat" <<<"$out" || { echo "FAIL no anti-cheat note"; exit 1; }
grep -q "vm.max_map_count" <<<"$out" || { echo "FAIL no map count line"; exit 1; }
echo "gamecheck ok"
