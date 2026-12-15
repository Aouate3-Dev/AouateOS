#!/usr/bin/env bash
# Check that every Debian package AouateOS installs exists in Debian 13.
# Run inside a debian:trixie container (CI does this before building the
# ISO), so a renamed or removed package is reported up front instead of
# failing at first boot on a real machine.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
cd "$ROOT" || exit 1

# Same repos an installed system uses: main + contrib + non-free, backports,
# and i386 for Steam.
. /etc/os-release
src=/etc/apt/sources.list.d/debian.sources
key=$(awk '/^Signed-By:/ {print $2; exit}' "$src")
sed -i 's/^Components: main$/Components: main contrib non-free non-free-firmware/' "$src"
cat > /etc/apt/sources.list.d/aouateos-check.sources <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: ${VERSION_CODENAME}-backports
Components: main contrib non-free non-free-firmware
Signed-By: ${key}
EOF
dpkg --add-architecture i386
apt-get update -qq

names=$(python3 - <<'PY'
import glob, re

skip = {"plexmediaserver", "code", "tailscale", "cloudflared", "nvidia-container-toolkit", "claude-desktop"}   # from third-party repos, not Debian
ours = re.compile(r"^aouateos(-|$)")
found = set()

def add(tok):
    tok = tok.strip().rstrip("\\").strip()
    if not tok or tok.startswith(("-", "$", '"', "'", "#")) or "$" in tok:
        return
    if tok in ("trixie-backports",) or tok in skip or ours.match(tok):
        return
    if re.fullmatch(r"[a-z0-9][a-z0-9.+-]+(:i386|:amd64)?", tok):
        found.add(tok)

# Install commands in first-boot steps and tools, with continuation lines.
for path in glob.glob("packaging/*/usr/lib/aouateos/**/*", recursive=True) + \
            glob.glob("packaging/*/usr/sbin/*") + glob.glob("packaging/*/usr/bin/*"):
    try:
        text = open(path, encoding="utf-8").read()
    except (IsADirectoryError, UnicodeDecodeError):
        continue
    text = text.replace("\\\n", " ")
    for line in text.splitlines():
        line = line.split("#", 1)[0]
        m = re.search(r"(?:apt_install|apt-get install)\s+(.*?)(?:;|\|\||&&|\bthen\b|$)", line)
        if m and "()" not in line:
            for tok in m.group(1).split():
                add(tok)
        # Bash arrays of package names: name=(a b c)
        m = re.search(r"\b(?:common|pkgs|packages)=\((.*?)\)", line)
        if m:
            for tok in m.group(1).split():
                add(tok)
    # Arrays that span lines.
    for m in re.finditer(r"\b(?:common|pkgs|packages)=\(([^)]*)\)", text, re.S):
        for tok in m.group(1).split():
            add(tok)

# Package Depends/Recommends.
for path in glob.glob("packaging/*/DEBIAN/control"):
    text = open(path).read().replace("\n ", " ")
    for line in text.splitlines():
        if line.startswith(("Depends:", "Recommends:", "Pre-Depends:")):
            for rel in line.split(":", 1)[1].split(","):
                for alt in rel.split("|"):
                    add(alt.split("(")[0])

# Live image package lists.
for path in glob.glob("iso/config/package-lists/*"):
    for line in open(path):
        line = line.split("#", 1)[0].strip()
        if line and not line.startswith("!"):
            for tok in line.split():
                add(tok)

print("\n".join(sorted(found)))
PY
)

missing=()
for p in $names; do
    if [ -z "$(apt-cache policy "$p" 2>/dev/null | awk '/Candidate:/ {print $2}' | grep -v '(none)')" ]; then
        # Virtual packages have no candidate but can still be installed.
        if ! apt-cache showpkg "$p" 2>/dev/null | sed -n '/^Reverse Provides:/,$p' | grep -q '[a-z]'; then
            missing+=("$p")
        fi
    fi
done

count=$(echo "$names" | wc -w)
if [ ${#missing[@]} -gt 0 ]; then
    echo "Packages not available in Debian ${VERSION_CODENAME}:"
    printf '  %s\n' "${missing[@]}"
    exit 1
fi
echo "All $count packages are available in Debian ${VERSION_CODENAME}."
