#!/bin/bash
# aouateos-disk mount / unmount / forget / format / rescan, with stand-in system tools and
# two fake block devices (/dev/sdx = "system disk", /dev/sdy = a data disk). Needs root (mknod).
set -u
cd "$(dirname "$0")/.." || exit 1
[ "$(id -u)" = 0 ] || { echo "disk-test: run as root (sudo)"; exit 0; }
for d in /dev/sdx /dev/sdx2 /dev/sdy /dev/sdy1; do [ ! -e "$d" ] || { echo "disk-test: $d exists here; skipping"; exit 0; }; done
T=$(mktemp -d)
cleanup() { rm -f /dev/sdx /dev/sdx2 /dev/sdy /dev/sdy1; rm -rf "${T:?}"; }
trap cleanup EXIT
mknod /dev/sdx b 7 190 2>/dev/null && mknod /dev/sdx2 b 7 191 && mknod /dev/sdy b 7 192 && mknod /dev/sdy1 b 7 193 || { echo "disk-test: can't create device nodes here; skipping"; exit 0; }
fails=0
ok() { echo "  PASS  $1"; }
no() { echo "  FAIL  $1"; fails=$((fails + 1)); }

mkdir -p "$T/bin" "$T/mnt" "$T/lib" "$T/st"
: > "$T/mounted"; : > "$T/calls"
printf 'UUID=1111 / ext4 defaults 0 1\n' > "$T/fstab"
sed "s#^AOUATEOS_STATE=.*#AOUATEOS_STATE=$T/st#" packaging/aouateos-base/usr/lib/aouateos/lib.sh > "$T/lib/lib.sh"
sed "s#/usr/lib/aouateos/lib.sh#$T/lib/lib.sh#" packaging/aouateos-base/usr/sbin/aouateos-disk > "$T/tool"; chmod +x "$T/tool"

stub() { printf '#!/bin/bash\n%s\n' "$2" > "$T/bin/$1"; chmod +x "$T/bin/$1"; }
stub blkid 'dev=$(basename "${@: -1}"); f=$(echo "$*" | sed -n "s/.*-s \([A-Z]*\).*/\1/p"); cat "'"$T"'/attr.$dev.$f" 2>/dev/null; true'
stub lsblk 'case "$*" in
 "-nsro NAME /dev/sdx2") printf "sdx2\nsdx\n" ;;
 "-nsro NAME /dev/sdx") echo sdx ;;
 "-nsro NAME /dev/sdy1") printf "sdy1\nsdy\n" ;;
 "-nsro NAME /dev/sdy") echo sdy ;;
 "-rno MOUNTPOINTS "*) grep "^${3} " "'"$T"'/mounted" | cut -d" " -f2 ;;
 "-rno FSTYPE "*) cat "'"$T"'/fstype.$(basename "$3")" 2>/dev/null; true ;;
 "-rno NAME /dev/sdy") if [ -e "'"$T"'/haspart" ]; then printf "sdy\nsdy1\n"; else echo sdy; fi ;;
 "-dno TYPE /dev/sdy") echo disk ;;
 "-dno TYPE /dev/sdy1") echo part ;;
 "-nlo PATH,TYPE /dev/sdy") printf "/dev/sdy disk\n/dev/sdy1 part\n" ;;
esac'
stub findmnt 'case "$*" in
 "-no SOURCE /") echo /dev/sdx2 ;;
 "-no SOURCE "*) exit 1 ;;
 "-rno TARGET -S "*) grep "^${4} " "'"$T"'/mounted" | cut -d" " -f2 | head -n1 ;;
esac'
stub mount 'echo "mount $*" >> "'"$T"'/calls"; [ -e "'"$T"'/mountfail" ] && exit 32; echo "${@: -2:1} ${@: -1}" >> "'"$T"'/mounted"'
stub umount 'echo "umount $*" >> "'"$T"'/calls"; [ -e "'"$T"'/busy" ] && exit 32; grep -v " $1\$" "'"$T"'/mounted" > "'"$T"'/m2"; mv "'"$T"'/m2" "'"$T"'/mounted"'
stub mountpoint 'grep -q " ${2}\$" "'"$T"'/mounted"'
for c in systemctl udevadm partprobe; do stub $c 'echo "'$c' $*" >> "'"$T"'/calls"'; done
stub wipefs 'if [ "$1" = -n ]; then [ -e "'"$T"'/sig" ] && echo "0x438 ext4"; exit 0; fi; echo "wipefs $*" >> "'"$T"'/calls"'
stub parted 'echo "parted $*" >> "'"$T"'/calls"'
for c in mkfs.ext4 mkfs.xfs mkfs.btrfs; do stub $c 'echo "'$c' $*" >> "'"$T"'/calls"'; done
export PATH="$T/bin:$PATH" AOUATEOS_FSTAB="$T/fstab" AOUATEOS_MNT="$T/mnt"
ref() { if "$T/tool" "$@" >"$T/out" 2>&1; then no "accepted: $*"; else ok "refused: $*  ($(head -c 70 "$T/out" | tr '\n' ' '))"; fi; }
run() { "$T/tool" "$@" >"$T/out" 2>&1; }

# ---- mount ----
echo ext4 > "$T/attr.sdy1.TYPE"; echo "T Plex" > "$T/attr.sdy1.LABEL"; echo "abcd-1234-ef" > "$T/attr.sdy1.UUID"
run mount /dev/sdy1 && ok "mounts a partition" || no "mount failed: $(cat "$T/out")"
[ -d "$T/mnt/t-plex" ] && ok "folder named from the label (t-plex)" || no "folder: $(ls "$T/mnt")"
grep -q "mount -o nosuid,nodev /dev/sdy1 $T/mnt/t-plex" "$T/calls" && ok "mounted nosuid,nodev" || no "mount options: $(cat "$T/calls")"
[ "$(grep -c aouateos-disk "$T/fstab")" = 0 ] && ok "no boot entry without --persist" || no "fstab changed"
ref mount /dev/sdy1
run unmount t-plex && ok "unmounts by name" || no "unmount failed: $(cat "$T/out")"
[ ! -d "$T/mnt/t-plex" ] && ok "empty folder removed" || no "folder left"

run mount /dev/sdy1 plex --persist && ok "mount --persist" || no "persist failed: $(cat "$T/out")"
grep -q "^UUID=abcd-1234-ef $T/mnt/plex ext4 nosuid,nodev,nofail,x-systemd.device-timeout=10 0 0 # aouateos-disk$" "$T/fstab" && ok "boot entry by UUID with nofail" || no "fstab: $(cat "$T/fstab")"
grep -q '^UUID=1111 / ext4' "$T/fstab" && ok "existing fstab lines kept" || no "root line lost"
[ -e "$T/fstab.aouateos-bak" ] && ok "fstab backed up first" || no "no backup"
run unmount plex --forget && ok "unmount --forget" || no "forget failed: $(cat "$T/out")"
[ "$(wc -l < "$T/fstab")" = 1 ] && grep -q '^UUID=1111 / ext4' "$T/fstab" && ok "only our line removed" || no "fstab after: $(cat "$T/fstab")"

# refusals
ref mount /dev/sdx2                       # system disk
ref mount /dev/sdy                        # no filesystem on the disk itself
ref mount /etc/passwd
ref mount '/dev/sdy1;reboot'
ref mount ../dev/sdy1
echo swap > "$T/attr.sdy1.TYPE"; ref mount /dev/sdy1
echo LVM2_member > "$T/attr.sdy1.TYPE"; ref mount /dev/sdy1
echo crypto_LUKS > "$T/attr.sdy1.TYPE"; ref mount /dev/sdy1
echo ext4 > "$T/attr.sdy1.TYPE"
ref mount /dev/sdy1 'Bad Name'
ref mount /dev/sdy1 ../x
mkdir -p "$T/mnt/full"; : > "$T/mnt/full/file"; ref mount /dev/sdy1 full
touch "$T/mountfail"; ref mount /dev/sdy1 fails; rm -f "$T/mountfail"
[ ! -d "$T/mnt/fails" ] && ok "failed mount leaves no folder behind" || no "folder left after failure"
ref unmount /etc
ref unmount /
ref unmount "$T/mnt"
ref unmount "$T/mnt/a/b"
run mount /dev/sdy1 busy1 && touch "$T/busy"; ref unmount busy1; rm -f "$T/busy"; run unmount busy1
printf 'UUID=2 %s/taken ext4 defaults 0 0\n' "$T/mnt" >> "$T/fstab"; sed -i "s#^UUID=2 .*#UUID=2 $T/mnt/taken ext4 defaults 0 0#" "$T/fstab"
ref mount /dev/sdy1 taken --persist

# a boot entry the tool didn't write is never touched by forget
printf 'UUID=3 %s/mine ext4 defaults 0 0\n' "$T/mnt" > "$T/fstab.other"; cp "$T/fstab" "$T/fstab.before"
run forget "$T/mnt/mine"; cmp -s "$T/fstab" "$T/fstab.before" && ok "forget leaves lines it didn't add" || no "forget touched other lines"

# ---- format ----
: > "$T/calls"
run format /dev/sdy ext4 DATA && ok "formats a blank disk" || no "format failed: $(cat "$T/out")"
grep -q 'parted -s /dev/sdy mklabel gpt mkpart data 1MiB 100%' "$T/calls" && grep -q 'mkfs.ext4 -q -F -m 0 -L DATA /dev/sdy1' "$T/calls" && ok "one GPT partition, then ext4 with label" || no "format calls: $(cat "$T/calls")"
: > "$T/calls"; run format /dev/sdy1 xfs MEDIA && grep -q 'mkfs.xfs -q -f -L MEDIA /dev/sdy1' "$T/calls" && ok "xfs on a partition" || no "xfs: $(cat "$T/out")"
run format /dev/sdy1 btrfs MEDIA && grep -q 'mkfs.btrfs' "$T/calls" && ok "btrfs on a partition" || no "btrfs"
echo ext4 > "$T/fstype.sdy1"; touch "$T/sig"
ref format /dev/sdy1 ext4 DATA            # already has a filesystem, no --wipe
run format /dev/sdy1 ext4 DATA --wipe && ok "--wipe allows erasing existing data" || no "wipe failed: $(cat "$T/out")"
rm -f "$T/sig" "$T/fstype.sdy1"; touch "$T/haspart"; ref format /dev/sdy ext4 DATA; rm -f "$T/haspart"
ref format /dev/sdx ext4 DATA --wipe
ref format /dev/sdx2 ext4 DATA --wipe
ref format /dev/sdy1 ntfs DATA
ref format /dev/sdy1 ext4 'bad label'
ref format /dev/sdy1 ext4 'WAYTOOLONGLABELX'
ref format /dev/sdy1 ext4 'a;b'
echo "/dev/sdy1 $T/mnt/x" > "$T/mounted"; ref format /dev/sdy1 ext4 DATA --wipe; : > "$T/mounted"
echo lvm > "$T/fstype.sdy1"; echo LVM2_member > "$T/fstype.sdy1"; ref format /dev/sdy1 ext4 DATA --wipe; rm -f "$T/fstype.sdy1"

# ---- rescan ----
run rescan && ok "rescan runs (no controllers here is fine)" || no "rescan: $(cat "$T/out")"

# unchanged behaviour: encrypt is still the only other command
ref bogus
[ "$fails" = 0 ] && echo "disk: all good" || { echo "disk: $fails FAILED"; exit 1; }
