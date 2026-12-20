#!/usr/bin/env bash
# Download every Debian package an install with these choices needs, into a local apt
# repository that goes on the install medium (offline install).
#
#   scripts/make-offline-repo.sh --desktop xfce --extras "rdp touch" --toolkits "pentest tablet" \
#                                [--kernel standard] [--extra-pkg NAME]... [--out DIR]
#   scripts/make-offline-repo.sh ... --report     only list what is and is not Debian (no download)
#
# Result: DIR (default build/offline-repo) with the .deb files, Packages, Release, MANIFEST.txt
# and NOT-BUNDLED.txt (choices that come from outside Debian and still need internet).
# Build it the same day as the ISO: the packages must match the ISO's versions.
# Needs a Debian 13 host (root) or podman/docker, and internet.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../distro.conf
. "$ROOT/distro.conf"

DESKTOP=xfce EXTRAS="" TOOLKITS="" KERNEL=standard OUT="$ROOT/build/offline-repo" REPORT=0 NATIVE=0
EXTRA_PKGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --desktop) DESKTOP=$2; shift 2 ;;
        --extras) EXTRAS=$2; shift 2 ;;
        --toolkits) TOOLKITS=$2; shift 2 ;;
        --kernel) KERNEL=$2; shift 2 ;;
        --extra-pkg) EXTRA_PKGS+=("$2"); shift 2 ;;
        --out) OUT=$2; shift 2 ;;
        --report) REPORT=1; shift ;;
        --native) NATIVE=1; shift ;;
        -h|--help) sed -n 2,13p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
done
collect() { python3 "$ROOT/scripts/offline-collect.py" --desktop "$DESKTOP" --extras "$EXTRAS" --toolkits "$TOOLKITS" --kernel "$KERNEL" "$@"; }

if [ "$REPORT" = 1 ]; then
    n=$(collect | wc -l)
    echo "Debian packages to bundle (before dependencies): $n"
    echo "From outside Debian (need internet after the install):"
    tp=$(collect --third-party)
    if [ -n "$tp" ]; then echo "$tp" | sed 's/^/  - /'; else echo "  (none)"; fi
    exit 0
fi

native_ok() {
    [ "$(id -u)" -eq 0 ] || return 1
    grep -q "VERSION_CODENAME=$DEBIAN_SUITE" /etc/os-release 2>/dev/null
}
if [ "$NATIVE" != 1 ] && ! native_ok; then
    engine=$(command -v podman || command -v docker || true)
    [ -n "$engine" ] || { echo "Need a Debian $DEBIAN_SUITE host (root) or podman/docker." >&2; exit 1; }
    mkdir -p "$OUT"
    # The output folder must be inside the project folder for the container to see it.
    OUT=$(cd "$OUT" && pwd)
    case "$OUT" in "$ROOT"/*) ;; *) echo "--out must be inside $ROOT" >&2; exit 1 ;; esac
    rel=${OUT#"$ROOT"/}
    echo ">> downloading packages inside debian:$DEBIAN_SUITE via $(basename "$engine")"
    args=(--desktop "$DESKTOP" --extras "$EXTRAS" --toolkits "$TOOLKITS" --kernel "$KERNEL" --out "/src/$rel" --native)
    for p in "${EXTRA_PKGS[@]}"; do args+=(--extra-pkg "$p"); done
    exec "$engine" run --rm --privileged -v "$ROOT:/src" -w /src "docker.io/library/debian:$DEBIAN_SUITE" \
        bash -c 'apt-get update -qq && apt-get install -y -qq python3 apt-utils ca-certificates >/dev/null && scripts/make-offline-repo.sh "$@"' _ "${args[@]}"
fi

# ---- native part: Debian 13, root ----
mkdir -p "$OUT"; rm -f "$OUT"/*.deb "$OUT"/Packages* "$OUT"/Release "$OUT"/MANIFEST.txt "$OUT"/NOT-BUNDLED.txt
command -v apt-ftparchive >/dev/null || apt-get install -y -qq apt-utils >/dev/null
command -v python3 >/dev/null || apt-get install -y -qq python3 >/dev/null

# The same sources the installed system uses (non-free firmware, updates and security).
rm -f /etc/apt/sources.list.d/*.sources /etc/apt/sources.list
cat > /etc/apt/sources.list.d/debian.sources <<SRC
Types: deb
URIs: http://deb.debian.org/debian
Suites: $DEBIAN_SUITE $DEBIAN_SUITE-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: http://security.debian.org/debian-security
Suites: $DEBIAN_SUITE-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
SRC
wanted=$(collect)
case "$wanted" in *:i386*) dpkg --add-architecture i386 ;; esac
apt-get update -q

want_r=() want_n=() missing=()
available() { apt-cache policy "$1" 2>/dev/null | awk '/Candidate:/ && $2 != "(none)" {f=1} END {exit !f}'; }
while read -r flag pkg; do
    [ -n "$pkg" ] || continue
    if available "$pkg"; then
        if [ "$flag" = R ]; then want_r+=("$pkg"); else want_n+=("$pkg"); fi
    else
        missing+=("$pkg")
    fi
done <<<"$wanted"
for p in "${EXTRA_PKGS[@]}"; do
    if available "$p"; then want_r+=("$p"); else missing+=("$p"); fi
done
echo ">> ${#want_r[@]} packages (with recommends) + ${#want_n[@]} (without), ${#missing[@]} not in Debian $DEBIAN_SUITE"

export DEBIAN_FRONTEND=noninteractive
dl() { # no|install packages...   (recommends: --no-install-recommends / --install-recommends)
    local rec=$1; shift
    [ $# -gt 0 ] || return 0
    apt-get install -y -q --download-only "--$rec-recommends" "$@"
}
# Without recommends first, so a recommend that cannot be fetched never sinks the dependencies.
dl no-install "${want_n[@]}"
dl no-install "${want_r[@]}"
dl install "${want_r[@]}" || echo "!! some recommended packages could not be downloaded (continuing)"

cp /var/cache/apt/archives/*.deb "$OUT/"
( cd "$OUT"
  apt-ftparchive packages . > Packages
  gzip -kf Packages
  apt-ftparchive release . > Release
  ls -1 ./*.deb | sed 's|^\./||' > MANIFEST.txt )
{
    for m in "${missing[@]}"; do echo "package not in Debian $DEBIAN_SUITE: $m"; done
    collect --third-party | sed 's/^/outside Debian: /'
} > "$OUT/NOT-BUNDLED.txt"
echo ">> $(wc -l < "$OUT/MANIFEST.txt") packages, $(du -sh "$OUT" | cut -f1), in $OUT"
[ ! -s "$OUT/NOT-BUNDLED.txt" ] || { echo ">> still needs internet after the install:"; sed 's/^/     /' "$OUT/NOT-BUNDLED.txt"; }
