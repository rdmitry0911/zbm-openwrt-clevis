#!/bin/bash
# Keys, cursor and scrolling of the operator's lists (overlay/lib/zbm-ui.sh);
# needs only bash. Real key bytes go in, the drawn screen is checked.
# shellcheck disable=SC2034
source "$(dirname "$0")/../overlay/lib/zbm-ui.sh"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
UI_TTY=/dev/null; bad=0
U=$'\033[A'; D=$'\033[B'; R=$'\033[C'; L=$'\033[D'; E=$'\n'; PD=$'\033[6~'; PU=$'\033[5~'; END=$'\033[F'; HOME_=$'\033OH'; ESC=$'\033'
check() { if [ "$2" = "$3" ]; then echo "ok   $1 -> $2"; else echo "FAIL $1: $2, expected $3"; bad=1; fi; }
t() { # NAME EXPECTED KEYS ITEMS EXTRA
  local r items=()
  [ "$4" -eq 0 ] || mapfile -t items < <(seq -f 'item %g' 1 "$4")
  printf '%s' "$3" >"${T}/k"
  if UI_EXTRA="$5" ui_pick T "${items[@]}" <"${T}/k"; then r="${UI_CHOICE}"; else r=shell; fi
  check "$1" "${r}" "$2"
}
t "enter" 0 "${E}" 3
t "down down enter" 2 "${D}${D}${E}" 3
t "ESC O B (application mode)" 1 $'\033OB\n' 3
t "up wraps to the shell" shell "${U}${E}" 3
t "down wraps to the first" 0 "${D}${D}${D}${D}${E}" 3
t "right chooses" 1 "${D}${R}" 3
t "digit chooses at once" 1 "2" 3
t "digit that is not there" 0 "9${E}" 3
t "digits are items, not positions" 1 "${PD}2" 30
t "beyond nine with arrows" 10 "${D}${D}${D}${D}${D}${D}${D}${D}${D}${D}${E}" 14
t "page down, page up" 1 "${PD}${D}${PU}${E}" 30
t "page down stops at the last item" 13 "${PD}${PD}${E}" 14
t "end, home" 0 "${END}${HOME_}${E}" 30
t "arrow to an extra row" z "${D}${D}${E}" 2 "z Snapshots;u Unlock more;"
t "letter of an extra row" u "u" 2 "z Snapshots;u Unlock more;"
t "left goes back" b "${L}" 2 "b Back"
t "esc goes back" b "${ESC}" 2 "b Back"
t "unknown sequence is ignored" 0 $'\033[15~\n' 2
t "terminal gone" shell "" 2

ui_yes A B < <(printf '%s' "${E}"); check "yes/no, enter" "$?" 0
ui_yes A B < <(printf '%s' "${D}${E}"); check "yes/no, down enter" "$?" 1

# unlock screen: an arrow or an empty line opens the choices, the rest is a passphrase
ok() { [ "$1" = right ]; }
u() { UI_ACTION=""; ui_unlock N "$2" ok "why" < <(printf '%s' "$3"); check "unlock: $1" "$?/${UI_ACTION}" "$4"; }
u "passphrase" 1 $'right\n' 0/trust
u "wrong, then right" 1 $'wrong\nright\n' 0/trust
u "cannot trust" 0 $'right\n' 0/once
u "enter, boot once" 1 "${E}${D}${E}"$'right\n' 0/once
u "arrow, menu" 1 "${D}${E}${D}${D}${E}"$'right\n' 0/menu
u "shell" 1 "${E}s" 1/

# what is on the screen: 12 of 30 rows, the cursor among them
UI_TTY="${T}/screen"; ui_clear() { : >"${UI_TTY}"; }
mapfile -t items < <(seq -f 'item %g' 1 30)
UI_NOTE=" why not"; UI_EXTRA="z Snapshots" ui_pick T "${items[@]}" < <(printf '%s' "${PD}${D}${E}")
check "cursor on the chosen row" "$(grep -c $'\033\[7m>    item 14 ' "${T}/screen")" 1
check "rows shown" "$(grep -c 'item ' "${T}/screen")" 12
check "position" "$(grep -c '3-14 of 30' "${T}/screen")" 1
check "note and extra rows" "$(grep -cE 'why not|Snapshots|Shell' "${T}/screen")" 3
exit "${bad}"
