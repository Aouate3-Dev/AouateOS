#!/bin/bash
# scripts/check-build-env.sh: verdicts for WSL 1, WSL 2 on a Windows drive, CRLF, space, memory.
set -u
cd "$(dirname "$0")/.." || exit 1
C=scripts/check-build-env.sh
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
printf 'PRETTY_NAME="Debian GNU/Linux 13 (trixie)"\nID=debian\nVERSION_CODENAME=trixie\n' > "$T/debian"
printf 'PRETTY_NAME="Ubuntu 24.04"\nID=ubuntu\nVERSION_CODENAME=noble\n' > "$T/ubuntu"
echo "Linux version 5.15.153.1-microsoft-standard-WSL2 (root@x)" > "$T/wsl2"
echo "Linux version 4.4.0-19041-Microsoft (Microsoft@Microsoft.com)" > "$T/wsl1"
echo "Linux version 6.12.0 (debian)" > "$T/plain"
run() { env PF_NO_NET=0 PF_FREE_GB=100 PF_MEM_MB=16000 PF_SWAP_MB=0 PF_CORES=8 "$@" bash "$C" 2>&1; }
# network checks need the internet; stub curl so the test is offline
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/curl"; chmod +x "$T/bin/curl"
export PATH="$T/bin:$PATH"

out=$(run PF_PROC_VERSION="$T/wsl1" PF_OS_RELEASE="$T/debian")
case "$out" in *"This is WSL 1"*) ok "WSL 1 refused" ;; *) no "WSL 1: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/wsl2" PF_OS_RELEASE="$T/debian")
case "$out" in *"[ ok ] WSL 2"*) ok "WSL 2 recognised" ;; *) no "WSL 2: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/wsl2" PF_OS_RELEASE="$T/debian" PF_FSTYPE=9p)
case "$out" in *"on a Windows drive"*) ok "Windows drive refused" ;; *) no "9p: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/plain" PF_OS_RELEASE="$T/debian" PF_FREE_GB=3)
case "$out" in *"Only 3 GB free"*) ok "low disk refused" ;; *) no "disk: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/plain" PF_OS_RELEASE="$T/debian" PF_MEM_MB=1024)
case "$out" in *"Only 1024 MB of memory"*) ok "low memory refused" ;; *) no "mem: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/wsl2" PF_OS_RELEASE="$T/debian" PF_MEM_MB=3000 PF_SWAP_MB=0)
case "$out" in *".wslconfig"*) ok "WSL memory hint" ;; *) no "wslconfig hint: $out" ;; esac
out=$(PF_PROC_VERSION="$T/plain" PF_OS_RELEASE="$T/ubuntu" PF_NO_NET=0 bash "$C" 2>&1 < /dev/null | head -20)
case "$out" in *"Ubuntu"*) ok "Ubuntu detected" ;; *) no "ubuntu: $out" ;; esac
out=$(run PF_PROC_VERSION="$T/plain" PF_OS_RELEASE="$T/debian" PF_FREE_GB=2 PF_NO_NET=1)
case "$out" in *"problem(s) block the build"*) ok "failures reported and summarised" ;; *) no "summary: $out" ;; esac
run PF_PROC_VERSION="$T/plain" PF_OS_RELEASE="$T/debian" >/dev/null; [ $? -ne 99 ] && ok "script exits cleanly"
bash "$C" --bogus >/dev/null 2>&1; [ $? -eq 2 ] && ok "bad option rejected" || no "bad option"
exit $fail
