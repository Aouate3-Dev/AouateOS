# A random fortune, said by a cow, when you log in to a terminal (ssh, console).
# Turn it off for your user with:  touch ~/.nofortune   (delete the file to get it back)
# shellcheck shell=sh
case $- in
*i*)
	if [ -z "${AOUATEOS_FORTUNE_SHOWN:-}" ] && [ ! -e "$HOME/.nofortune" ] &&
		command -v fortune >/dev/null 2>&1 && command -v cowsay >/dev/null 2>&1; then
		AOUATEOS_FORTUNE_SHOWN=1
		export AOUATEOS_FORTUNE_SHOWN
		fortune -s 2>/dev/null | cowsay 2>/dev/null
	fi ;;
esac
