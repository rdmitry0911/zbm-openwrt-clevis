#!/bin/bash
# Keys and paging of ui_pick (overlay/lib/zbm-ui.sh); needs only bash.
# shellcheck disable=SC2329,SC2034
source "$(dirname "$0")/../overlay/lib/zbm-ui.sh"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
UI_TTY=/dev/null; bad=0
ui_clear() { :; }
ui_print() { :; }
_ui_read() { :; }
# the next key of the test; E is Enter
ui_key() {
  local k
  while :; do
    k="$(head -c 1 "${T}/k")"; tail -c +2 "${T}/k" >"${T}/k2"; mv "${T}/k2" "${T}/k"
    [ -n "${k}" ] || { printf s; return; }
    [ "${k}" != E ] || k="${1:0:1}"
    case "$1" in *"${k}"*) printf '%s' "${k}"; return ;; esac
  done
}
t() { # EXPECTED KEYS ITEMS EXTRA
  local r items=()
  [ "$3" -eq 0 ] || mapfile -t items < <(seq -f 'item %g' 1 "$3")
  printf '%s' "$2" >"${T}/k"
  if UI_EXTRA="$4" ui_pick T "${items[@]}"; then r="${UI_CHOICE}"; else r=shell; fi
  if [ "${r}" = "$1" ]; then echo "ok   $2 of $3 -> ${r}"; else echo "FAIL $2 of $3: ${r}, expected $1"; bad=1; fi
}
t 0 E 3; t 2 3 3; t shell 9s 3            # a number that is not there is ignored
t 9 n1 12; t 11 n3 12; t 9 nE 12          # second page
t 0 nn1 12; t 8 n9n9 12; t 8 9 9          # and back to the first
t z z 2 "z snapshots;u unlock more;"; t u xu 2 "z snapshots;u unlock more;"
t b b 0 "b back"; t shell s 0 ""
exit "${bad}"
