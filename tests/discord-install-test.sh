#!/bin/bash
# install_discord: downloads, refuses a non-.deb, installs through apt.
set -euo pipefail
cd "$(dirname "$0")/.."
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/pkg/DEBIAN"
printf 'Package: fake\nVersion: 1\nArchitecture: all\nMaintainer: t <t@example.com>\nDescription: t\n' > "$T/pkg/DEBIAN/control"
dpkg-deb --build "$T/pkg" "$T/good.deb" >/dev/null
echo "<html>not a deb</html>" > "$T/bad.deb"
cat > "$T/bin/curl" <<SH
#!/bin/bash
out=; while [ \$# -gt 0 ]; do case "\$1" in -o) out=\$2; shift ;; esac; shift; done
cp "\$SRC" "\$out"
SH
chmod +x "$T/bin/curl"
export PATH=$T/bin:$PATH
{ echo 'retry() { shift; "$@"; }; apt_install() { echo "$*" > "$T/installed"; }; log() { echo "$*"; }'
  sed -n '/^install_deb_url() {/,/^}/p;/^install_discord() {/p;/^install_trillian() {/p' packaging/aouateos-base/usr/sbin/aouateos-tools; } > "$T/fn.sh"
# shellcheck disable=SC1091
. "$T/fn.sh"
SRC=$T/good.deb install_discord
grep -q 'discord.deb' "$T/installed"
rm -f "$T/installed"
if SRC=$T/bad.deb install_discord >/dev/null; then echo "FAIL: a non-deb was installed"; exit 1; fi
[ ! -e "$T/installed" ]
SRC=$T/good.deb install_trillian
grep -q 'trillian.deb' "$T/installed"
echo "discord installer ok"
