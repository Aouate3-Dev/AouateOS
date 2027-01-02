#!/bin/bash
# aouateos-secreport: parses Lynis and debsecan output, survives a missing tool, never trusts stale files.
set -u
cd "$(dirname "$0")/.." || exit 1
R=packaging/aouateos-base/usr/sbin/aouateos-secreport
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
export TESTDIR="$T" AOUATEOS_SECREPORT_DIR="$T/out" AOUATEOS_LYNIS_REPORT="$T/lynis.dat" AOUATEOS_LYNIS="$T/lynis" AOUATEOS_DEBSECAN="$T/debsecan" AOUATEOS_NOTIFY="$T/notify" AOUATEOS_SUITE=trixie
cat > "$T/lynis" <<'EOF'
#!/bin/sh
cat > "$AOUATEOS_LYNIS_REPORT" <<'R'
hardening_index=71
lynis_tests_done=263
warning[]=SSH-7440|AllowUsers and AllowGroups not set|-|-|
warning[]=PKGS-7392|Found one or more vulnerable packages|-|-|
suggestion[]=AUTH-9262|Install a PAM module for password strength testing|-|-|
suggestion[]=BOOT-5122|Set a password on GRUB boot loader|-|-|
suggestion[]=KRNL-6000|Check sysctl key x|-|-|
R
EOF
cat > "$T/debsecan" <<'EOF'
#!/bin/sh
echo "args: $*" > "$TESTDIR/debsecan-args"
printf 'CVE-2025-0001 openssl\nCVE-2025-0002 openssl\nCVE-2025-0003 curl\nnot a line\nCVE-2025-0004 bad;pkg\nCVE-2025-0002 openssl\n'
EOF
printf '#!/bin/sh\necho "$1|$2" >> "%s/notified"\n' "$T" > "$T/notify"
chmod +x "$T/lynis" "$T/debsecan" "$T/notify"

out=$(python3 -I "$R" run --notify 2>&1)
echo "$out" | grep -q 'Hardening index: 71/100, 2 warning(s), 3 suggestion(s)' && ok "Lynis index, warnings and suggestions are read" || no "lynis summary: $out"
echo "$out" | grep -q 'fixable vulnerability: 2 (3 CVEs)' && ok "debsecan: 2 packages, 3 distinct CVEs; junk lines ignored" || no "debsecan summary: $out"
grep -q -- '--suite trixie --only-fixed' "$T/debsecan-args" && ok "debsecan asks only for fixable issues" || no "debsecan args: $(cat "$T/debsecan-args")"
[ "$(stat -c %a "$T/out/latest.json")" = 600 ] && [ "$(stat -c %a "$T/out")" = 700 ] && ok "report is private (700/600)" || no "modes"
python3 -I "$R" show | jq -e '.lynis.index==71 and .vulnerabilities.packages[0].name=="openssl" and .vulnerabilities.packages[0].cves==2' >/dev/null && ok "show returns the JSON" || no "show"
python3 -I "$R" text | grep -q 'UPDATE   openssl (2 CVEs' && ok "text lists packages to update" || no "text"
grep -q '^Security report: needs a look' "$T/notified" 2>/dev/null && ok "--notify sends an alert when something needs a look" || no "no alert"

# a missing tool is reported, not fatal; a stale Lynis file is not reused
rm -f "$T/notified"; echo "hardening_index=99" > "$T/lynis.dat"
printf '#!/bin/sh\nexit 0\n' > "$T/lynis"; printf '#!/bin/sh\necho no network >&2; exit 1\n' > "$T/debsecan"
out=$(python3 -I "$R" run --notify 2>&1)
echo "$out" | grep -q 'Hardening audit: not available' && ok "a stale Lynis file is never reused" || no "stale file used: $out"
echo "$out" | grep -q 'Known vulnerabilities: not available (no network)' && ok "debsecan failure is reported with its reason" || no "debsecan error: $out"
[ ! -e "$T/notified" ] && ok "no alert when nothing was found" || no "alert on empty report"
AOUATEOS_DEBSECAN="$T/missing" python3 -I "$R" run 2>&1 | grep -q 'not installed' && ok "a missing tool is explained" || no "missing tool"
python3 -I "$R" bogus >/dev/null 2>&1; [ $? = 2 ] && ok "unknown command refused" || no "bogus accepted"
AOUATEOS_SECREPORT_DIR="$T/none" python3 -I "$R" text >/dev/null 2>&1; [ $? != 0 ] && ok "text without a report says so" || no "text with no report"
[ "$fail" = 0 ] && echo "secreport checks ok"
exit "$fail"
