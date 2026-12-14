#!/usr/bin/env bash
# aouateos-proxy generated config: private-CA mode vs Let's Encrypt public mode.
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-proxy
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AOUATEOS_PROXY_CONF=$T/proxy.conf AOUATEOS_PROXY_ROUTES=$T/routes
fail=0
chk() { # description, command...
    local d=$1; shift
    if "$@" >/dev/null 2>&1; then :; else echo "FAIL: $d"; fail=1; fi
}
has() { grep -qF -- "$2" <<<"$1"; }

printf 'DOMAIN=home.lan\n' > "$AOUATEOS_PROXY_CONF"
cf=$(bash "$S" caddyfile); rt=$(bash "$S" route-text plex 127.0.0.1:32400)
chk "lan: panel uses the private CA" has "$cf" "tls internal"
chk "lan: panel name uses the domain" has "$cf" "panel.home.lan, :443"
chk "lan: panel is not restricted" bash -c '! grep -q remote_ip <<<"$1"' _ "$cf"
chk "lan: route uses the private CA" has "$rt" "tls internal"

out=$(bash "$S" public home.example.com me@example.com 2>&1); rc=$?
[ "$rc" = 0 ] || { echo "FAIL: public mode refused: $out"; fail=1; }
cf=$(bash "$S" caddyfile); rt=$(bash "$S" route-text plex 127.0.0.1:32400)
st=$(bash "$S" status)
chk "public: status says public" has "$st" "mode=public"
chk "public: status shows domain" has "$st" "domain=home.example.com"
chk "public: ACME email is set" has "$cf" "email me@example.com"
chk "public: route has no private CA" bash -c '! grep -q "tls internal" <<<"$1"' _ "$rt"
chk "public: route is under the real domain" has "$rt" "plex.home.example.com {"
chk "public: panel stays private-CA" has "$cf" "tls internal"
chk "public: panel limited to private networks" has "$cf" "remote_ip private_ranges"
chk "public: panel is refused from the internet" has "$cf" "403"
chk "public: panel isn't named under the public domain" bash -c '! grep -q "panel.home.example.com" <<<"$1"' _ "$cf"

for bad in "nodots" "bad_domain.com" "-x.example.com" "a..b.com" 'x.com;rm' "has space.com" ""; do
    bash "$S" public "$bad" me@example.com >/dev/null 2>&1 && { echo "FAIL: accepted domain '$bad'"; fail=1; }
done
for bad in "nope" "a@b" 'a b@example.com' "x@y.com;id" ""; do
    bash "$S" public home.example.com "$bad" >/dev/null 2>&1 && { echo "FAIL: accepted email '$bad'"; fail=1; }
done
st=$(bash "$S" status); chk "bad input leaves settings alone" has "$st" "domain=home.example.com"

bash "$S" lan >/dev/null 2>&1
st=$(bash "$S" status); rt=$(bash "$S" route-text plex 127.0.0.1:32400)
chk "back to lan mode" has "$st" "mode=lan"
chk "lan again: route uses private CA" has "$rt" "tls internal"
exit $fail
