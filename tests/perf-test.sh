#!/usr/bin/env bash
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
P=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-perf
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
export AOUATEOS_PERF_ROOT=$T
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
"$P" on >/dev/null
chk "bbr and fq set" 'grep -q "tcp_congestion_control = bbr" "$T/etc/sysctl.d/92-aouateos-perf.conf" && grep -q "default_qdisc = fq" "$T/etc/sysctl.d/92-aouateos-perf.conf"'
chk "never disables mitigations" '! grep -rqi "mitigations" "$T"'
chk "nvme scheduler rule" 'grep -q "nvme.*none" "$T/etc/udev/rules.d/60-aouateos-ioscheduler.rules"'
chk "bfq for spinning disks" 'grep -q "rotational}==\"1\".*bfq" "$T/etc/udev/rules.d/60-aouateos-ioscheduler.rules"'
chk "thp madvise" 'grep -q madvise "$T/etc/tmpfiles.d/aouateos-thp.conf"'
chk "state on" '[ "$("$P" status | head -n1)" = state=on ]'
"$P" off >/dev/null
chk "files removed when off" '[ ! -e "$T/etc/sysctl.d/92-aouateos-perf.conf" ] && [ ! -e "$T/etc/udev/rules.d/60-aouateos-ioscheduler.rules" ]'
chk "state off" '[ "$("$P" status | head -n1)" = state=off ]'
chk "bad argument" '! "$P" bogus 2>/dev/null'
exit $fail
