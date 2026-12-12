# AouateOS login banner: one short status block for interactive logins.
case $- in *i*) ;; *) return 0 2>/dev/null || exit 0 ;; esac
[ -t 1 ] || return 0 2>/dev/null || exit 0
[ -z "${AOUATEOS_MOTD_SHOWN:-}" ] || return 0 2>/dev/null || exit 0
AOUATEOS_MOTD_SHOWN=1; export AOUATEOS_MOTD_SHOWN

_aos_name=$(sed -n 's/^PRETTY_NAME="\(.*\)"/\1/p' /etc/os-release 2>/dev/null)
_aos_ip=$(ip -4 -o route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
_aos_up=$(uptime -p 2>/dev/null | sed 's/^up //')
_aos_load=$(cut -d' ' -f1-3 /proc/loadavg 2>/dev/null)
_aos_disk=$(df -h / 2>/dev/null | awk 'NR==2 {print $3 " of " $2 " used (" $5 ")"}')

printf '\n  \033[1;38;5;75m  /\\    \033[0m\033[1m%s\033[0m\n' "${_aos_name:-AouateOS}"
printf '  \033[1;38;5;75m /--\\   \033[0m%s  ·  up %s\n' "$(hostname)" "${_aos_up:-?}"
printf '  \033[1;38;5;75m/    \\  \033[0m load %s  ·  disk %s\n\n' "${_aos_load:-?}" "${_aos_disk:-?}"
if [ -n "$_aos_ip" ]; then
    printf '  Web panel   https://%s/\n' "$_aos_ip"
fi
printf '  Services    aouateos-info      Setup   sudo aouateos-setup\n'
printf '\n'
unset _aos_name _aos_ip _aos_up _aos_load _aos_disk
