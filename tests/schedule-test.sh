#!/usr/bin/env bash
# aouateos-schedule with a stub systemctl and temporary directories (needs root).
# shellcheck disable=SC2034  # variables are read inside eval-ed check strings
set -uo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
S=$ROOT/packaging/aouateos-base/usr/sbin/aouateos-schedule
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/bin" "$T/tasks" "$T/units"
cat > "$T/bin/systemctl" <<E
#!/bin/sh
echo "\$*" >> "$T/sc"
case "\$1" in
  is-enabled) echo enabled ;;
  show) case "\$*" in *NextElapse*) echo "Tue 2026-12-15 03:30:00 PST";; *Result*) echo success;; *ExitTimestamp*) echo "Mon 2026-12-14 03:30:01 PST";; esac ;;
esac
E
chmod +x "$T/bin/systemctl"
export PATH=$T/bin:$PATH AOUATEOS_TASK_DIR=$T/tasks AOUATEOS_UNIT_DIR=$T/units
fail=0; chk() { if ! eval "$2"; then echo "FAIL $1"; fail=1; fi; }
if [ "$(id -u)" = 0 ]; then
    id=$("$S" add "Nightly check" daily 03:30 -- /usr/sbin/aouateos-check --quiet)
    chk "id is 8 hex" '[[ $id =~ ^[0-9a-f]{8}$ ]]'
    chk "timer has the schedule" 'grep -q "^OnCalendar=\*-\*-\* 03:30:00" "$T/units/aouateos-task-$id.timer"'
    chk "service alerts on failure" 'grep -q "OnFailure=aouateos-notify@%n.service" "$T/units/aouateos-task-$id.service"'
    chk "script holds the command" 'grep -q "aouateos-check --quiet" "$T/tasks/$id.sh" && [ "$(stat -c %a "$T/tasks/$id.sh")" = 700 ]'
    chk "timer enabled" 'grep -q "enable --now aouateos-task-$id.timer" "$T/sc"'
    out=$("$S" list)
    chk "list shows the task" '[[ $out == "task=$id|Nightly check|daily 03:30|on|Tue 2026-12-15 03:30:00 PST|success, Mon 2026-12-14 03:30:01 PST" ]]'
    id2=$("$S" add "Weekly" weekly Mon 04:15 -- echo hi); chk "weekly" 'grep -q "^OnCalendar=Mon \*-\*-\* 04:15:00" "$T/units/aouateos-task-$id2.timer"'
    id3=$("$S" add "Monthly" monthly 5 04:15 -- echo hi); chk "monthly" 'grep -q "^OnCalendar=\*-\*-05 04:15:00" "$T/units/aouateos-task-$id3.timer"'
    id4=$("$S" add "Boot" boot -- echo hi); chk "boot" 'grep -q "^OnBootSec=3min" "$T/units/aouateos-task-$id4.timer"'
    chk "bad time rejected" '! "$S" add X daily 25:99 -- echo hi 2>/dev/null'
    chk "bad day rejected" '! "$S" add X weekly Funday 03:00 -- echo hi 2>/dev/null'
    chk "monthly 31 rejected" '! "$S" add X monthly 31 03:00 -- echo hi 2>/dev/null'
    chk "bad name rejected" '! "$S" add "bad|name" daily 03:00 -- echo hi 2>/dev/null'
    chk "empty command rejected" '! "$S" add X daily 03:00 -- 2>/dev/null'
    chk "multi-line command rejected" '! "$S" add X daily 03:00 -- "$(printf "a\nb")" 2>/dev/null'
    chk "bad id rejected" '! "$S" remove "../../etc" 2>/dev/null'
    "$S" run "$id" >/dev/null; chk "run starts the service" 'grep -q "start --no-block aouateos-task-$id.service" "$T/sc"'
    "$S" disable "$id"; chk "disable" 'grep -q "disable --now aouateos-task-$id.timer" "$T/sc"'
    "$S" remove "$id"; chk "remove deletes everything" '[ ! -e "$T/units/aouateos-task-$id.timer" ] && [ ! -e "$T/tasks/$id.conf" ] && [ ! -e "$T/tasks/$id.sh" ]'
fi
[ $fail = 0 ] && echo "scheduled tasks: ok"
exit $fail
