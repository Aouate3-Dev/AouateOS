#!/bin/bash
# The first-boot runner's back-off: a step that keeps failing must not be retried on every boot.
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SRC=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-firstboot
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fail=1; }
mkdir -p "$T/steps" "$T/state" "$T/bin"
cat > "$T/steps/50-bad.sh" <<'EOF'
#!/bin/bash
echo ran >> "$COUNT"; exit 1
EOF
# Only the step loop and what follows it (the parts before need root, apt and the network).
{
    echo 'set -uo pipefail'
    echo "STEPS=$T/steps STATE=$T/state"
    sed -n '/^failed=0 deferred=0/,$p' "$SRC"
} | sed "s|/usr/sbin/aouateos-notify|$T/bin/notify|g; s|systemctl --no-block reboot|true|" > "$T/runner"
printf '#!/bin/sh\nexit 0\n' > "$T/bin/notify"; chmod +x "$T/bin/notify"
export COUNT=$T/count
svc() { INVOCATION_ID=abc bash "$T/runner" >/dev/null 2>&1; }
runs() { [ -e "$COUNT" ] && wc -l < "$COUNT" || echo 0; }

svc; [ "$(runs)" = 1 ] && ok "first failure: tried" || no "first run: $(runs)"
svc; [ "$(runs)" = 2 ] && ok "second boot retries once more straight away" || no "second: $(runs)"
svc; [ "$(runs)" = 2 ] && ok "then it waits (an hour) instead of stalling every boot" || no "third: $(runs)"
[ -s "$T/state/50-bad.failed" ] && ok "failure count is remembered" || no "no .failed file"
INVOCATION_ID='' bash "$T/runner" >/dev/null 2>&1; [ "$(runs)" = 3 ] && ok "running it by hand always tries" || no "manual: $(runs)"
# After the wait the step runs again.
echo "3 $(( $(date +%s) - 25000 ))" > "$T/state/50-bad.failed"
svc; [ "$(runs)" = 4 ] && ok "after the wait it is tried again" || no "after wait: $(runs)"
# A success clears the record.
printf '#!/bin/bash\nexit 0\n' > "$T/steps/50-bad.sh"
INVOCATION_ID='' bash "$T/runner" >/dev/null 2>&1
[ -e "$T/state/50-bad.done" ] && [ ! -e "$T/state/50-bad.failed" ] && ok "success marks it done and forgets the failures" || no "success"
[ "$fail" = 0 ] && echo "firstboot back-off: all good"
exit $fail
