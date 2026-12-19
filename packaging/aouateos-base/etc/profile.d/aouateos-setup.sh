# Offer the setup wizard at an admin's first interactive login until it has
# been done once (console or SSH).
# The live installer session is not an installed system: no setup wizard there.
if grep -qw 'boot=live' /proc/cmdline 2>/dev/null; then
    if [ -r /run/aouateos-live-failed ] && [ -t 1 ]; then printf '\n'; cat /run/aouateos-live-failed; printf '\n'; fi
elif [ ! -e /var/lib/aouateos/setup-done ] && [ -t 0 ] && [ -t 1 ] && [ -n "${PS1:-}" ] \
   && [ -z "${AOUATEOS_SETUP_ASKED:-}" ] \
   && id -nG 2>/dev/null | tr ' ' '\n' | grep -qxE 'sudo|admins'; then
    export AOUATEOS_SETUP_ASKED=1
    printf '\n  AouateOS has not been set up yet.\n'
    printf '  Run the setup wizard now? [Y/n] '
    read -r _ans
    case "${_ans:-y}" in
        [Nn]*) printf '  Later: sudo aouateos-setup\n\n' ;;
        *) sudo /usr/sbin/aouateos-setup ;;
    esac
    unset _ans
fi
