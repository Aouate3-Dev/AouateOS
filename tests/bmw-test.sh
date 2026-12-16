#!/bin/bash
# aouateos-bmw helper: cable report and COM mapping, with a fake sysfs and prefix.
set -u
cd "$(dirname "$0")/.." || exit 1
B=packaging/aouateos-desktop/usr/bin/aouateos-bmw
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
fail=0
ok() { echo "PASS: $1"; }
no() { echo "FAIL: $1"; fail=1; }
mkdir -p "$T/sys/ttyUSB0" "$T/prefix/dosdevices"
echo 1 > "$T/sys/ttyUSB0/latency_timer"
out=$(AOUATEOS_BMW_SYSFS="$T/sys" bash "$B" cable)
case "$out" in *"ttyUSB0: latency_timer=1 ms"*) ok "cable report" ;; *) no "cable report: $out" ;; esac
out=$(AOUATEOS_BMW_SYSFS="$T/none" bash "$B" cable)
case "$out" in *"No FTDI"*) ok "no cable message" ;; *) no "no cable: $out" ;; esac
AOUATEOS_BMW_PREFIX="$T/prefix" bash "$B" com ttyUSB0 >/dev/null
[ "$(readlink "$T/prefix/dosdevices/com1")" = /dev/ttyUSB0 ] && ok "COM1 mapped" || no "COM1 mapping"
AOUATEOS_BMW_PREFIX="$T/prefix" bash "$B" com '../../etc/passwd' >/dev/null 2>&1 && no "bad device accepted" || ok "bad device refused"
[ "$(readlink "$T/prefix/dosdevices/com1")" = /dev/ttyUSB0 ] && ok "mapping untouched by bad input" || no "mapping changed"
exit $fail
