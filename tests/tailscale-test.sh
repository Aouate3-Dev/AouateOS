#!/bin/bash
# aouateos-tailscale up: the sign-in link must be printed even when "tailscale up" itself prints nothing.
set -u
fail=0; ok() { echo "  PASS  $1"; }; no() { echo "  FAIL  $1"; fail=1; }
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin"
cat > "$t/bin/tailscale" <<'STUB'
#!/bin/sh
case $1 in
up) sleep 30 ;;
status)
    n=$(cat "$TSDIR/n" 2>/dev/null || echo 0); echo $((n + 1)) > "$TSDIR/n"
    if [ "$n" -lt 1 ]; then echo '{"BackendState":"NeedsLogin","AuthURL":"https://login.tailscale.com/a/abc123"}'
    else echo '{"BackendState":"Running","AuthURL":""}'; fi ;;
ip) echo 100.64.0.9 ;;
esac
STUB
for c in systemctl aouateos-firewall sleep; do printf '#!/bin/sh\nexit 0\n' > "$t/bin/$c"; done
chmod +x "$t/bin/"*
sed 's/^need_root$/:/; s/^    need_root$/    :/' packaging/aouateos-base/usr/sbin/aouateos-tailscale > "$t/ts"
out=$(TSDIR=$t PATH="$t/bin:$PATH" timeout 60 bash "$t/ts" up 2>&1); rc=$?
[ $rc = 0 ] && ok "sign-in finishes" || no "rc=$rc: $out"
[[ $out == *"https://login.tailscale.com/a/abc123"* ]] && ok "link is printed" || no "no link: $out"
[[ $out == *"Connected: 100.64.0.9"* ]] && ok "reports the address" || no "not connected: $out"
exit $fail
