#!/usr/bin/env bash
# Check that this machine can build the AouateOS ISO, and say how to fix what can't.
#   scripts/check-build-env.sh            check (host mode: native Debian build or a container)
#   scripts/check-build-env.sh --fix      also install missing packages (needs sudo/root, Debian or Ubuntu)
#   scripts/check-build-env.sh --native   check only what a native live-build run needs (used inside the container)
# Exit 0: ready (warnings allowed). Exit 1: something blocks the build.
# Works on Debian, Ubuntu and WSL 2 (Debian or Ubuntu distro). Windows itself is not supported:
# run this inside WSL 2, in your Linux home folder (not /mnt/c).
set -u

ROOT=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=../distro.conf
. "$ROOT/distro.conf"

FIX=0; NATIVE_ONLY=0
for a in "$@"; do
    case "$a" in
        --fix) FIX=1 ;;
        --native) NATIVE_ONLY=1 ;;
        -h|--help) sed -n 2,8p "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown option: $a" >&2; exit 2 ;;
    esac
done

# Overrides so the checks can be tested without the real machine.
PROC_VERSION=${PF_PROC_VERSION:-/proc/version}
OS_RELEASE=${PF_OS_RELEASE:-/etc/os-release}
BUILD_DIR=${PF_BUILD_DIR:-$ROOT/build}

NEED_GB=${PF_NEED_GB:-25}
NEED_MB=${PF_NEED_MB:-4096}
NOTES=()
FAILS=0; WARNS=0

if [ -t 1 ]; then G=$'\e[32m'; Y=$'\e[33m'; R=$'\e[31m'; N=$'\e[0m'; else G=; Y=; R=; N=; fi
ok()   { printf '%s[ ok ]%s %s\n' "$G" "$N" "$1"; }
warn() { printf '%s[warn]%s %s\n' "$Y" "$N" "$1"; WARNS=$((WARNS + 1)); [ -z "${2:-}" ] || NOTES+=("$2"); }
bad()  { printf '%s[FAIL]%s %s\n' "$R" "$N" "$1"; FAILS=$((FAILS + 1)); [ -z "${2:-}" ] || NOTES+=("$2"); }
have() { command -v "$1" >/dev/null 2>&1; }

if [ "$(uname -s)" != Linux ]; then
    echo "This is $(uname -s). The ISO builds on Linux: on Windows open a WSL 2 terminal (wsl --install -d Debian), then run this again." >&2
    exit 1
fi

# ---- where are we ----
WSL=0; WSL_VER=
if grep -qi microsoft "$PROC_VERSION" 2>/dev/null; then
    WSL=1
    # WSL 2 runs a real Linux kernel ("microsoft-standard-WSL2"); WSL 1 reports "Microsoft".
    if grep -qi "WSL2" "$PROC_VERSION" 2>/dev/null; then WSL_VER=2; else WSL_VER=1; fi
fi
ID=$(sed -n 's/^ID=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -n1)
CODENAME=$(sed -n 's/^VERSION_CODENAME=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -n1)
PRETTY=$(sed -n 's/^PRETTY_NAME=//p' "$OS_RELEASE" 2>/dev/null | tr -d '"' | head -n1)
echo "AouateOS build check: ${PRETTY:-unknown Linux}$([ "$WSL" = 1 ] && echo " (WSL $WSL_VER)")"
echo

if [ "$WSL" = 1 ]; then
    if [ "$WSL_VER" = 1 ]; then
        bad "This is WSL 1. The ISO build needs mounts and chroots that WSL 1 can't do." \
            "In PowerShell: wsl --set-version <distro name> 2   (list names with: wsl -l -v)"
    else
        ok "WSL 2"
    fi
fi

# ---- how will it build ----
MODE=
if [ "$ID" = debian ] && [ "$CODENAME" = "$DEBIAN_SUITE" ]; then
    MODE=native; ok "Debian $DEBIAN_SUITE: can build directly"
elif [ "$NATIVE_ONLY" = 1 ]; then
    MODE=native
    bad "Not Debian $DEBIAN_SUITE (this is ${PRETTY:-unknown})" "Run the build on Debian $DEBIAN_SUITE or let scripts/build-iso.sh use a container."
else
    if have podman && podman info >/dev/null 2>&1; then MODE=container; ok "podman works: will build in a debian:$DEBIAN_SUITE container"
    elif have docker && docker info >/dev/null 2>&1; then MODE=container; ok "docker works: will build in a debian:$DEBIAN_SUITE container"
    elif have docker || have podman; then
        bad "$(have docker && echo docker || echo podman) is installed but not usable by this user (daemon not running, or no permission)" \
            "Start it (Docker Desktop: enable WSL integration for this distro), or: sudo usermod -aG docker \$USER and open a new terminal."
    elif [ "${AOUATEOS_FORCE_NATIVE:-0}" = 1 ]; then
        MODE=native; warn "Not Debian $DEBIAN_SUITE; AOUATEOS_FORCE_NATIVE=1 so live-build will run here" \
            "Native builds on Ubuntu need: sudo apt install debootstrap debian-archive-keyring live-build"
    else
        bad "Not Debian $DEBIAN_SUITE, and no podman or docker" \
            "Easiest: install Debian in WSL (PowerShell: wsl --install -d Debian) and build there. Or: sudo apt install podman"
    fi
fi

# ---- files and line endings ----
fstype=$(df -PT "$ROOT" 2>/dev/null | awk 'NR==2 {print $2}')
[ -z "${PF_FSTYPE:-}" ] || fstype=$PF_FSTYPE
case "$ROOT:$fstype" in
    /mnt/[a-z]/*:*|*:9p|*:drvfs|*:fuseblk|*:vboxsf|*:cifs|*:ntfs|*:ntfs3)
        bad "The AouateOS folder is on a Windows drive ($ROOT, $fstype). Linux permissions and device files don't work there, and it is very slow." \
            "Copy it into your Linux home: cp -r \"$ROOT\" ~/AouateOS && cd ~/AouateOS   (or git clone it there)" ;;
    *) ok "Source is on a Linux filesystem ($fstype)" ;;
esac
crlf=$(grep -lU $'\r' "$ROOT"/scripts/*.sh "$ROOT"/packaging/build-debs.sh "$ROOT"/distro.conf "$ROOT"/iso/auto/* 2>/dev/null | head -n3 | tr '\n' ' ')
if [ -n "$crlf" ]; then
    bad "Windows line endings (CRLF) in: $crlf" \
        "Clone again inside WSL, or: git config --global core.autocrlf input && git rm --cached -r -q . && git reset --hard"
else
    ok "Scripts have Unix line endings"
fi

# ---- tools ----
# Required: what a build can't start without. live-build installs the image-making tools
# (squashfs-tools, xorriso, mtools, syslinux-utils) itself when it needs them, so those are
# only "recommended" here: --fix installs them up front, otherwise they are just noted.
MISSING=(); SOFT=()
need() { have "$1" || MISSING+=("$2"); }
soft() { have "$1" || SOFT+=("$2"); }
need bash bash; need xz xz-utils; need gzip gzip
if [ "$MODE" = native ]; then
    need lb live-build; need dpkg-deb dpkg-dev; need debootstrap debootstrap; need go golang-go
    [ -e /usr/share/keyrings/debian-archive-keyring.gpg ] || MISSING+=(debian-archive-keyring)
    [ -e "/usr/share/debootstrap/scripts/$DEBIAN_SUITE" ] || MISSING+=(debootstrap)
    soft mksquashfs squashfs-tools; soft xorriso xorriso; soft mformat mtools; soft isohybrid syslinux-utils
fi
[ "$NATIVE_ONLY" = 1 ] || { soft git git; soft make make; soft curl curl; }
dedupe() { awk 'NF && !s[$0]++' | tr '\n' ' '; }
read -r -a MISSING <<<"$(printf '%s\n' "${MISSING[@]:-}" | dedupe)"
read -r -a SOFT <<<"$(printf '%s\n' "${SOFT[@]:-}" | dedupe)"
if [ "$FIX" = 1 ] && have apt-get && { [ "$(id -u)" -eq 0 ] || have sudo; } && [ "$((${#MISSING[@]} + ${#SOFT[@]}))" -gt 0 ]; then
    SUDO=; [ "$(id -u)" -eq 0 ] || SUDO=sudo
    echo ">> installing: ${MISSING[*]:-} ${SOFT[*]:-}"
    if $SUDO apt-get update -qq && $SUDO apt-get install -y "${MISSING[@]:-}" "${SOFT[@]:-}" >/dev/null; then
        ok "Installed ${MISSING[*]:-} ${SOFT[*]:-}"; MISSING=(); SOFT=()
    else
        bad "Couldn't install ${MISSING[*]:-} ${SOFT[*]:-}" "Install them by hand: sudo apt install ${MISSING[*]:-} ${SOFT[*]:-}"; MISSING=(); SOFT=()
    fi
fi
if [ "${#MISSING[@]}" -gt 0 ]; then
    bad "Missing: ${MISSING[*]}" "Install them: sudo apt install ${MISSING[*]}   (or re-run with --fix)"
else
    ok "Required programs are installed"
fi
[ "${#SOFT[@]}" -eq 0 ] || warn "Not installed yet (the build adds what it needs): ${SOFT[*]}" ""

# Go version for the panel (go.mod says what is needed).
if [ "$MODE" = native ] && have go; then
    want=$(sed -n 's/^go \([0-9][0-9]*\.[0-9][0-9]*\).*/\1/p' "$ROOT/panel/go.mod" 2>/dev/null | head -n1)
    got=$(go env GOVERSION 2>/dev/null | sed 's/^go//; s/^\([0-9][0-9]*\.[0-9][0-9]*\).*/\1/')
    if [ -n "$want" ] && [ -n "$got" ] && [ "$(printf '%s\n%s\n' "$want" "$got" | sort -V | head -n1)" != "$want" ]; then
        bad "Go $got is older than the panel needs (go $want)" "Use Debian $DEBIAN_SUITE's golang-go (go 1.24), or install a newer Go from go.dev/dl"
    else
        ok "Go $got"
    fi
fi

# ---- permissions ----
if [ "$MODE" = native ] || [ "$NATIVE_ONLY" = 1 ]; then
    if [ "$(id -u)" -eq 0 ]; then ok "Running as root"
    elif have sudo && sudo -n true 2>/dev/null; then ok "sudo works without a prompt"
    elif have sudo; then warn "Not root. The build needs root: run it as: sudo scripts/build-iso.sh" ""
    else bad "Not root and no sudo" "Run as root"; fi
    # Can this system mount things (WSL 2 and VMs sometimes can't inside restricted shells)?
    if [ "$(id -u)" -eq 0 ]; then
        t=$(mktemp -d)
        if mount -t tmpfs none "$t" 2>/dev/null; then umount "$t"; ok "Mounting works"
        else bad "Can't mount filesystems here (the build needs it)" "On WSL: make sure you're in WSL 2 and not in a restricted container; in a container run with --privileged"; fi
        rmdir "$t" 2>/dev/null
    fi
fi

# ---- space and memory ----
mkdir -p "$BUILD_DIR" 2>/dev/null
free_gb=${PF_FREE_GB:-$(df -Pk "$BUILD_DIR" 2>/dev/null | awk 'NR==2 {printf "%d", $4/1048576}')}
if [ -z "$free_gb" ]; then warn "Couldn't read free disk space" ""
elif [ "$free_gb" -lt "$NEED_GB" ]; then
    bad "Only ${free_gb} GB free where the build runs; it needs about ${NEED_GB} GB" \
        "Free space, or on WSL grow the virtual disk / move the folder to a bigger drive."
else ok "${free_gb} GB free (need about ${NEED_GB})"; fi
mem_mb=${PF_MEM_MB:-$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)}
swap_mb=${PF_SWAP_MB:-$(awk '/SwapTotal/ {printf "%d", $2/1024}' /proc/meminfo 2>/dev/null)}
if [ -n "$mem_mb" ]; then
    if [ "$mem_mb" -lt 2048 ]; then
        bad "Only ${mem_mb} MB of memory; the build needs at least 4 GB (squashfs compression)" \
            "$([ "$WSL" = 1 ] && echo 'Give WSL more: create C:\Users\<you>\.wslconfig with  [wsl2]  memory=8GB  swap=8GB  then run: wsl --shutdown' || echo 'Add RAM or swap.')"
    elif [ $((mem_mb + ${swap_mb:-0})) -lt "$NEED_MB" ]; then
        warn "Memory plus swap is ${mem_mb}+${swap_mb:-0} MB; the build may be killed. 4 GB or more is comfortable." \
            "$([ "$WSL" = 1 ] && echo 'WSL: in C:\Users\<you>\.wslconfig set [wsl2] memory=8GB swap=8GB, then: wsl --shutdown')"
    else ok "Memory ${mem_mb} MB (+${swap_mb:-0} MB swap)"; fi
fi
cores=${PF_CORES:-$(nproc 2>/dev/null || echo 1)}
[ "$cores" -ge 4 ] && ok "$cores CPU cores" || warn "$cores CPU core(s): the build works but takes a long time (about 30 minutes on 4 cores)" ""

# ---- network ----
# curl may not be installed yet (a bare container), so fall back to DNS plus a TCP connect.
reach() {
    if have curl; then curl -sI --max-time 15 "https://$1" >/dev/null 2>&1 || curl -sI --max-time 15 "http://$1" >/dev/null 2>&1; return; fi
    getent hosts "$1" >/dev/null 2>&1 && timeout 10 bash -c "exec 3<>/dev/tcp/$1/443" 2>/dev/null
}
if [ "${PF_NO_NET:-0}" = 1 ]; then
    warn "No network (test mode)" ""
else
    nfail=0
    for host in deb.debian.org security.debian.org github.com; do
        if reach "$host"; then :
        else warn "Can't reach $host (a proxy can cause this; the build itself will tell)" "Check the network, DNS and any proxy (WSL: try  ping 1.1.1.1  and  cat /etc/resolv.conf; VPNs often break WSL DNS)"; nfail=1; fi
    done
    [ "$nfail" = 0 ] && ok "Debian mirrors and GitHub reachable"
fi

# ---- WSL extras ----
if [ "$WSL" = 1 ] && [ "$WSL_VER" = 2 ]; then
    warn "Keep Windows awake during the build (about 30 to 60 minutes): sleep or hibernate stops WSL mid-build." ""
fi

echo
if [ "$FAILS" -gt 0 ]; then
    printf '%s%d problem(s) block the build:%s\n' "$R" "$FAILS" "$N"
    printf '%s\n' "${NOTES[@]:-}" | awk 'NF && !s[$0]++ {print "  - " $0}'
    exit 1
fi
printf '%sReady to build.%s%s\n' "$G" "$N" "$([ "$WARNS" -gt 0 ] && echo " ($WARNS warning(s) above.)")"
[ "$NATIVE_ONLY" = 1 ] || echo "Build:  make iso     (about 30 to 60 minutes; the ISO appears in build/)"
exit 0
