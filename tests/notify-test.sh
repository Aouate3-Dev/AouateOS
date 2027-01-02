#!/bin/bash
# aouateos-notify: phone (ntfy), webhook and email delivery, muting, and config handling.
# Needs root (the tool checks), jq and python3.
set -u
cd "$(dirname "$0")/.." || exit 1
N=packaging/aouateos-base/usr/sbin/aouateos-notify
M=packaging/aouateos-base/usr/sbin/aouateos-mail
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
T=$(mktemp -d); trap 'rm -rf "${T:?}"' EXIT
mkdir -p "$T/bin"
# fake curl records its arguments and stdin; fake mail tool records its arguments
cat > "$T/bin/curl" <<'EOF'
#!/bin/sh
{ echo "ARGS: $*"; for a in "$@"; do [ "$a" = "@-" ] && cat; done; } >> "$TESTLOG"
EOF
cat > "$T/bin/aouateos-mail" <<'EOF'
#!/bin/sh
echo "MAIL: $*" >> "$TESTLOG"
EOF
chmod +x "$T/bin/curl" "$T/bin/aouateos-mail"
export PATH="$T/bin:$PATH" TESTLOG="$T/log" AOUATEOS_NOTIFY_CONF="$T/notify.conf" AOUATEOS_MAIL_CONF="$T/mail.conf" AOUATEOS_MAIL_BIN="$T/bin/aouateos-mail"
: > "$T/log"
[ "$(id -u)" = 0 ] || { echo "SKIP: needs root"; exit 0; }

bash "$N" "Disk warning" "sda is hot"; [ ! -s "$T/log" ] && ok "nothing configured: nothing sent" || no "sent with no config"
bash "$N" --webhook 'https://hooks.example.com/x?a=1' && grep -qx 'WEBHOOK_URL=https://hooks.example.com/x?a=1' "$T/notify.conf" && ok "webhook saved" || no "webhook save"
[ "$(stat -c %a "$T/notify.conf")" = 600 ] && ok "config stays private (600)" || no "config mode"
bash "$N" --webhook 'https://x.example.com/$(reboot)' 2>/dev/null; [ $? != 0 ] && ok "shell characters in the webhook refused" || no "bad webhook accepted"
bash "$N" --webhook 'ftp://x' 2>/dev/null; [ $? != 0 ] && ok "non-http webhook refused" || no "ftp accepted"
bash "$N" "Disk warning" 'sda says "hot" \ and $(id)'
grep -q 'ARGS:.*hooks.example.com' "$T/log" && ok "webhook is called" || no "webhook not called: $(cat "$T/log")"
body=$(sed -n '/^{/p' "$T/log" | head -n1)
echo "$body" | jq -e '.host and .title=="Disk warning" and .kind=="disk" and (.message|contains("\"hot\""))' >/dev/null 2>&1 && ok "webhook body is valid JSON with kind and the message intact" || no "webhook body: $body"
bash "$N" --status | grep -qx 'webhook=https://hooks.example.com/x?a=1' && ok "status shows the webhook" || no "status"
: > "$T/log"; bash "$N" --mute disk; bash "$N" "Disk warning" x; [ ! -s "$T/log" ] && ok "a muted kind sends nothing anywhere" || no "mute ignored: $(cat "$T/log")"
bash "$N" "Backup failed" x; grep -q hooks.example.com "$T/log" && ok "other kinds still go out" || no "unmuted kind blocked"
bash "$N" --setup https://ntfy.sh/t1 >/dev/null; grep -qx 'WEBHOOK_URL=https://hooks.example.com/x?a=1' "$T/notify.conf" && grep -qx 'MUTE=disk' "$T/notify.conf" && ok "turning on the phone topic keeps webhook and mute settings" || no "setup dropped settings: $(cat "$T/notify.conf")"
: > "$T/log"; bash "$N" "UPS on battery" y; grep -q 'ntfy.sh/t1' "$T/log" && grep -q hooks.example.com "$T/log" && ok "phone and webhook both get the alert" || no "both: $(cat "$T/log")"
bash "$N" --off; grep -q NTFY_URL "$T/notify.conf" && no "--off left the phone topic" || ok "--off removes only the phone topic"
grep -q WEBHOOK_URL "$T/notify.conf" && ok "--off keeps the webhook" || no "--off removed the webhook"
echo '{"host":"x"}' > "$T/mail.conf"; : > "$T/log"; bash "$N" "UPS on battery" z; grep -q '^MAIL: send \[.*\] UPS on battery z' "$T/log" && ok "email is sent when set up" || no "mail: $(cat "$T/log")"
bash "$N" --webhook off; grep -q WEBHOOK_URL "$T/notify.conf" && no "webhook off failed" || ok "webhook can be turned off"

# ---- aouateos-mail ----
rm -f "$T/mail.conf"
st=$(python3 -I "$M" status); [ "$st" = '{"configured": false}' ] && ok "mail: not configured by default" || no "mail status: $st"
set_mail() { echo "$1" | python3 -I "$M" set 2>&1; }
good='{"host":"smtp.example.com","port":587,"security":"starttls","user":"me@example.com","password":"s3cret-pw","from":"alerts@example.com","to":"me@example.com, you@example.com"}'
set_mail "$good" | grep -q saved && ok "mail: settings saved" || no "mail set"
[ "$(stat -c %a "$T/mail.conf")" = 600 ] && ok "mail: file is private (600)" || no "mail mode"
st=$(python3 -I "$M" status); echo "$st" | grep -q 's3cret' && no "status leaks the password" || ok "mail: status never shows the password"
echo "$st" | jq -e '.configured and .host=="smtp.example.com" and (.to|length)==2' >/dev/null && ok "mail: status lists host and recipients" || no "mail status json: $st"
set_mail "${good/starttls/none}" | grep -q 'only allowed to a server on this network' && ok "mail: unencrypted to an internet host refused" || no "plaintext accepted"
set_mail '{"host":"192.168.1.5","port":25,"security":"none","from":"a@b.co","to":"c@d.co"}' | grep -q saved && ok "mail: unencrypted to a LAN server is allowed" || no "LAN plaintext"
set_mail "${good/alerts@example.com/a@b.co>\\nBcc: x@y.zz}" | grep -q 'not valid\|invalid' && ok "mail: header injection in the address refused" || no "injection accepted"
set_mail "${good/587/99999}" | grep -q 'between 1 and 65535' && ok "mail: bad port refused" || no "bad port"
set_mail "${good/smtp.example.com/bad host;x}" | grep -q 'not a valid server name' && ok "mail: bad host refused" || no "bad host"
echo "$good" | python3 -I "$M" set >/dev/null
echo '{"host":"smtp.example.com","port":587,"security":"starttls","user":"me@example.com","password":"","from":"alerts@example.com","to":"me@example.com"}' | python3 -I "$M" set | grep -q saved && jq -e '.password=="s3cret-pw" and (.to|length)==1' "$T/mail.conf" >/dev/null 2>&1 && ok "mail: an empty password keeps the saved one for the same user" || no "password not kept"
echo '{"host":"smtp.example.com","port":587,"security":"starttls","user":"other@example.com","password":"","from":"alerts@example.com","to":"me@example.com"}' | python3 -I "$M" set 2>&1 | grep -q 'enter the password' && ok "mail: a different user needs a password" || no "different user accepted without password"
python3 -I "$M" off >/dev/null; [ ! -e "$T/mail.conf" ] && ok "mail: off forgets the settings" || no "off"
python3 -I "$M" send s b 2>&1 | grep -q 'not set up' && ok "mail: send without setup says so" || no "send w/o setup"
[ "$fail" = 0 ] && echo "notify checks ok"
exit "$fail"
