#!/usr/bin/env bash
# Build every packaging/<name>/ tree into a .deb under build/debs/.
# Each tree is a filesystem image with a DEBIAN/ control directory.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../distro.conf
. "$ROOT/distro.conf"

OUT="$ROOT/build/debs"
STAGE_ROOT="$ROOT/build/pkgroot"
rm -rf "$OUT" "$STAGE_ROOT"
mkdir -p "$OUT" "$STAGE_ROOT"

for dir in "$ROOT"/packaging/*/; do
    name=$(basename "$dir")
    [ -f "$dir/DEBIAN/control" ] || continue

    stage="$STAGE_ROOT/$name"
    cp -a "$dir" "$stage"
    find "$stage" -name .keep -delete
    find "$stage" -name __pycache__ -prune -exec rm -rf {} +

    sed -i "s/@VERSION@/$DISTRO_VERSION/g" "$stage/DEBIAN/control"

    # The web panel is a compiled Go binary: build it into the package.
    if [ "$name" = "$DISTRO_ID-panel" ]; then
        command -v go >/dev/null || { echo "build-debs: Go is needed to build the panel (apt install golang-go)" >&2; exit 1; }
        (cd "$ROOT/panel" && CGO_ENABLED=0 GOTOOLCHAIN=local go build -buildvcs=false -trimpath -ldflags "-s -w" \
            -o "$stage/usr/sbin/$DISTRO_ID-panel" .)
    fi

    # Deterministic permissions: dirs 755, files 644, executables 755. A file that is executable in
    # the source tree stays executable (so a new script can't be shipped without its x bit).
    mapfile -t was_exec < <(cd "$stage" && find . -type f -perm /111)
    find "$stage" -type d -exec chmod 0755 {} +
    find "$stage" -type f -exec chmod 0644 {} +
    for exe in "${was_exec[@]}"; do chmod 0755 "$stage/$exe"; done
    for exe in "$stage"/usr/sbin/* "$stage"/usr/bin/* \
               "$stage"/usr/lib/"$DISTRO_ID"/firstboot.d/* \
               "$stage"/usr/lib/"$DISTRO_ID"/*.sh \
               "$stage"/usr/lib/"$DISTRO_ID"/*-notify \
               "$stage"/usr/lib/"$DISTRO_ID"/health-watch \
               "$stage"/etc/smartmontools/run.d/* "$stage"/etc/kernel/postinst.d/* "$stage"/etc/kernel/postrm.d/* \
               "$stage"/usr/lib/"$DISTRO_ID"/setup-autostart \
               "$stage"/usr/lib/"$DISTRO_ID"/branding/set-wallpaper \
               "$stage"/usr/lib/"$DISTRO_ID"/steam-autostart \
               "$stage"/usr/lib/"$DISTRO_ID"/live-session \
               "$stage"/usr/lib/"$DISTRO_ID"/installer-detect \
               "$stage"/usr/lib/"$DISTRO_ID"/run-calamares \
               "$stage"/usr/lib/"$DISTRO_ID"/touch-save \
               "$stage"/usr/lib/"$DISTRO_ID"/touch-session \
               "$stage"/DEBIAN/{preinst,postinst,prerm,postrm}; do
        [ -f "$exe" ] && chmod 0755 "$exe"
    done

    # Every regular file under /etc is a conffile.
    if [ -d "$stage/etc" ]; then
        (cd "$stage" && find etc -type f | sort | sed 's|^|/|') > "$stage/DEBIAN/conffiles"
        [ -s "$stage/DEBIAN/conffiles" ] || rm -f "$stage/DEBIAN/conffiles"
    fi

    # Stamp the version for aouateos-info.
    if [ "$name" = "$DISTRO_ID-base" ]; then
        mkdir -p "$stage/usr/share/$DISTRO_ID"
        # Build id: set by the updater, else the git commit, else today's date.
        build=${AOUATEOS_BUILD_ID:-$(git -C "$ROOT" rev-parse --short=8 HEAD 2>/dev/null || date +%Y%m%d)}
        printf '%s %s (build %s)\n' "$DISTRO_NAME" "$DISTRO_VERSION" "$build" > "$stage/usr/share/$DISTRO_ID/version"
    fi

    dpkg-deb --root-owner-group -Zxz --build "$stage" "$OUT/" >/dev/null
done

ls -1 "$OUT"
