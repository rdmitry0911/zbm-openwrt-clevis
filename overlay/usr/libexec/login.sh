#!/bin/sh
# zbm-openwrt-clevis console login, fail closed (replaces OpenWrt's base-files login.sh).
# OpenWrt's own version logs root in without a password ("login -f root") unless system.ttylogin is 1, and this
# image has no ttylogin until zbm-kcl-setup (rc.d S19) writes /etc/config/system: a console opened earlier in the
# boot was a root shell, and the TPM unseals the pool key for anyone root in the loader (owner, 2026-12-23).
# Now: password-less root only when zbm-kcl-setup has finished AND owrt.ttylogin=0 asked for it (debug only).

[ -t 0 ] && {
	tty_dev=$(readlink /proc/self/fd/0)
	case "$tty_dev" in
		/dev/console|/dev/tty[0-9]*)
			export TERM=${TERM:-linux}
			;;
		/dev/*)
			export TERM=vt102
			;;
	esac
}

if [ -e /run/zbm-progress/zbm-kcl-setup.done ] && [ "$(uci -q get system.@system[0].ttylogin)" = 0 ]; then
	exec /bin/login -f root
fi

# /bin/login lets an empty password in without asking: no console login while root has none or is locked ("*",
# lib/preinit/05_lock_root). The hash from owrt.root_password_hash is set by zbm-kcl-setup, too
if ! grep -q '^root:[^:*!]' /etc/shadow 2>/dev/null; then
	echo "Console login is off (owrt.root_password_hash is not set). Use ssh."
	sleep 3
	exit 1
fi

# not "login root": after a typo busybox asks for the name, and a password typed there is shown
exec /bin/login
