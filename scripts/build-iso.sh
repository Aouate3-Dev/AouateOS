#!/usr/bin/env bash
# Build the AouateOS installer ISO.
#
# On a Debian 13 host (as root) it runs live-build directly. Anywhere else
# it re-runs itself inside a privileged debian:trixie container using
# podman or docker. Output: build/<id>-<version>-amd64.hybrid.iso
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../distro.conf
. "$ROOT/distro.conf"
export DISTRO_NAME DISTRO_ID DISTRO_VERSION DEBIAN_SUITE DISTRO_ARCH

native_ok() {
    [ "$(id -u)" -eq 0 ] && grep -q "VERSION_CODENAME=$DEBIAN_SUITE" /etc/os-release 2>/dev/null
}

if [ "${1:-}" != "--native" ] && ! native_ok; then
    engine=$(command -v podman || command -v docker || true)
    [ -n "$engine" ] || { echo "Need a Debian $DEBIAN_SUITE host (root) or podman/docker." >&2; exit 1; }
    echo ">> building inside debian:$DEBIAN_SUITE via $(basename "$engine")"
    exec "$engine" run --rm --privileged \
        -v "$ROOT:/src" -w /src "docker.io/library/debian:$DEBIAN_SUITE" \
        bash -c "apt-get update -qq && \
                 apt-get install -y -qq live-build dpkg-dev xz-utils ca-certificates golang-go >/dev/null && \
                 scripts/build-iso.sh --native"
fi

command -v lb >/dev/null || { apt-get update -qq && apt-get install -y -qq live-build; }

"$ROOT/packaging/build-debs.sh"

WORK="$ROOT/build/iso-work"
rm -rf "$WORK"
cp -a "$ROOT/iso" "$WORK"
mkdir -p "$WORK/config/packages.chroot"
cp "$ROOT"/build/debs/*.deb "$WORK/config/packages.chroot/"

cd "$WORK"
lb clean --purge >/dev/null 2>&1 || true
lb config
lb build

iso=$(ls -1 "$WORK"/*.iso | head -n1)
mv "$iso" "$ROOT/build/"
echo ">> ISO: $ROOT/build/$(basename "$iso")"
