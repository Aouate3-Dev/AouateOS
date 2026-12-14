#!/bin/bash
# Checks that the Claude Desktop apt key is only trusted when its fingerprint matches.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export GNUPGHOME=$T/gnupg; mkdir -m 700 "$GNUPGHOME"
gpg --batch --quiet --passphrase '' --quick-generate-key "Test <t@example.com>" ed25519 sign never
FPR=$(gpg --with-colons --list-keys | awk -F: '$1 == "fpr" {print $10; exit}')
gpg --armor --export "$FPR" > "$T/key.asc"
mkdir -p "$T/bin" "$T/keys" "$T/lists"
cat > "$T/bin/curl" <<SH
#!/bin/bash
out=
while [ \$# -gt 0 ]; do case "\$1" in -fsSLo) out=\$2; shift ;; esac; shift; done
cp "$T/key.asc" "\$out"
SH
chmod +x "$T/bin/curl"
export PATH=$T/bin:$PATH AOUATEOS_KEYRING_DIR=$T/keys AOUATEOS_APT_LISTS=$T/lists
{ echo 'retry() { shift; "$@"; }; apt_install() { :; }; log() { echo "$*"; }'
  sed -n '/^add_claude_repo() {/,/^}/p' packaging/aouateos-base/usr/sbin/aouateos-tools; } > "$T/fn.sh"
# shellcheck disable=SC1091
. "$T/fn.sh"
AOUATEOS_CLAUDE_KEY_FPR=$FPR add_claude_repo
grep -q 'downloads.claude.ai/claude-desktop/apt/stable stable main' "$T/lists/claude-desktop.list"
[ -s "$T/keys/claude-desktop-archive-keyring.asc" ]
rm -f "$T"/lists/* "$T"/keys/*
if AOUATEOS_CLAUDE_KEY_FPR=0000000000000000000000000000000000000000 add_claude_repo >/dev/null; then echo "FAIL: wrong fingerprint accepted"; exit 1; fi
[ ! -e "$T/lists/claude-desktop.list" ] && [ ! -e "$T/keys/claude-desktop-archive-keyring.asc" ]
echo "claude repo key check ok"
