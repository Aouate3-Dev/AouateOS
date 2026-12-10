# Remind admins to run the setup wizard until it has been done once.
if [ ! -e /var/lib/aouateos/setup-done ] && [ -n "${PS1:-}" ] && id -nG 2>/dev/null | tr ' ' '\n' | grep -qxE 'sudo|admins'; then
    printf '\n  AouateOS isn'\''t set up yet. Run:  sudo aouateos-setup\n\n'
fi
