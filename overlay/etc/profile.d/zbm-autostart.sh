# After an interactive login: straight to the unlock screen while the system is
# not started; "s" there leads to this shell. owrt.autostart=n: plain shell.
case "$-" in
  *i*) ;;
  *) return 0 2>/dev/null || exit 0 ;;
esac
[ -z "${ZBM_AUTOSTART_PROFILE_DONE:-}" ] || return 0
export ZBM_AUTOSTART_PROFILE_DONE=1

if ! grep -qs '^ZBM_AUTOSTART=n' /run/zbm-runtime/kcl.env; then
  if [ ! -e /run/zbm-autoboot.done ]; then
    echo " The automatic start is running, please wait."
    _zbm_wait=0
    while [ ! -e /run/zbm-autoboot.done ] && [ "${_zbm_wait}" -lt 120 ]; do sleep 1; _zbm_wait=$((_zbm_wait + 1)); done
    unset _zbm_wait
  fi
  [ ! -e /run/zbm-autoboot.failed ] || /usr/bin/zbm-start
fi
echo " zbm-start  unlock and boot"
