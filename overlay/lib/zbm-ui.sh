#!/bin/bash
# Operator dialogue of zbm-openwrt-clevis, shared by the ZFS and the LUKS path.
#
# One screen per decision: what happened, what differs, one prompt. The usual
# answer is the passphrase (or Enter); everything else is in a list behind an empty
# Enter. Lists: arrows and Enter.
# Dialogue goes to the terminal, results to variables or the exit status, so the
# functions are safe inside hooks whose stdout is captured.

[ -n "${_ZBM_UI:-}" ] && return 0
_ZBM_UI=1

UI_TTY=/dev/tty
{ : >"${UI_TTY}"; } 2>/dev/null || UI_TTY=/dev/stderr

ui_bold() { printf '\033[1m%s\033[0m' "$*"; }
ui_warn() { printf '\033[1;33m%s\033[0m' "$*"; }
ui_print() { printf '%b\n' "$*" >"${UI_TTY}"; }
ui_clear() { printf '\033[H\033[2J' >"${UI_TTY}"; }

# text from disks and the command line: no control characters on the terminal
ui_clean() { printf '%s' "$1" | tr -d '\000-\037\177' | cut -c1-"${2:-400}"; }

_ui_read() {
  if [ "${UI_TTY}" = /dev/tty ]; then read "$@" </dev/tty; else read "$@"; fi
}

# One key press by name: up, down, left, right, home, end, pgup, pgdn, esc, enter,
# eof, or the character itself in lower case.
ui_key() {
  local k seq=""
  IFS= _ui_read -rsn1 k || { printf eof; return 0; }
  case "${k}" in
    "") printf enter; return 0 ;;
    $'\033') ;;
    *) printf '%s' "${k,,}"; return 0 ;;
  esac
  # an arrow is ESC [ A or ESC O A; a lone ESC has nothing behind it
  while IFS= _ui_read -rsn1 -t 0.3 k; do
    seq="${seq}${k}"
    case "${seq}" in "[" | O) ;; *[A-Za-z~]) break ;; esac
  done
  case "${seq}" in
    ?A) printf up ;; ?B) printf down ;; ?C) printf right ;; ?D) printf left ;;
    ?H | "[1~" | "[7~") printf home ;; ?F | "[4~" | "[8~") printf end ;;
    "[5~") printf pgup ;; "[6~") printf pgdn ;;
    "") printf esc ;; *) printf other ;;
  esac
}

# List with a cursor. Arrows and Enter are enough; the character in front of a row
# chooses it at once. Rows are "KEY LABEL"; numbered ones scroll, the others stay.
# _ui_list HEADER ROW... -> UI_ROW (the KEY, or the number of a numbered row)
# HEADER empty: drawn in place below the text that is there (short rows only).
_ui_list() {
  local header="$1" cur=0 top=0 height=12 drawn=0 n num=0 i k key row out
  local -a rows
  shift
  rows=("$@"); n=$#
  for row in "${rows[@]}"; do case "${row%% *}" in [0-9]*) num=$((num + 1)) ;; esac; done
  while :; do
    if [ "${cur}" -lt "${num}" ]; then
      [ "${cur}" -ge "${top}" ] || top="${cur}"
      [ "${cur}" -lt $((top + height)) ] || top=$((cur - height + 1))
    fi
    out=""
    for ((i = 0; i < n; i++)); do
      if [ "${i}" -lt "${num}" ]; then
        [ "${i}" -ge "${top}" ] && [ "${i}" -lt $((top + height)) ] || continue
      elif [ "${i}" -eq "${num}" ] && [ "${num}" -gt 0 ]; then
        [ "${num}" -le "${height}" ] || out="${out}"$'\033[K'"     $((top + 1))-$((top + height > num ? num : top + height)) of ${num}"$'\n'
        [ -z "${UI_NOTE:-}" ] || out="${out}"$'\n'"${UI_NOTE}"$'\n'
        out="${out}"$'\n'
      fi
      key="${rows[i]%% *}"
      [ "${#key}" -eq 1 ] || key=" "    # 10 and more have no key
      row="${key}  $(ui_clean "${rows[i]#* }" 72)"
      if [ "${i}" -eq "${cur}" ]; then out="${out}"$'\033[K \033[7m> '"${row} "$'\033[0m\n'
      else out="${out}"$'\033[K   '"${row}"$'\n'; fi
    done
    if [ -n "${header}" ]; then ui_clear; ui_print " $(ui_bold "$(ui_clean "${header}" 76)")\n"
    elif [ "${drawn}" -gt 0 ]; then printf '\033[%dA' "${drawn}" >"${UI_TTY}"; fi
    printf '%s' "${out}" >"${UI_TTY}"
    drawn="$(printf '%s' "${out}" | wc -l)"

    k="$(ui_key)"
    case "${k}" in
      up) cur=$(((cur + n - 1) % n)) ;;
      down) cur=$(((cur + 1) % n)) ;;
      home) cur=0 ;;
      end) cur=$((n - 1)) ;;
      pgup) cur=$((cur > height ? cur - height : 0)) ;;
      pgdn) # to the last item first, then to the end
        if [ "${cur}" -lt $((num - 1)) ]; then cur=$((cur + height < num ? cur + height : num - 1)); else cur=$((n - 1)); fi ;;
      enter | right) UI_ROW="${rows[cur]%% *}"; return 0 ;;
      eof) UI_ROW=s; return 0 ;;
      left | esc) for row in "${rows[@]}"; do [ "${row%% *}" != b ] || { UI_ROW=b; return 0; }; done ;;
      ?) for row in "${rows[@]}"; do [ "${row%% *}" != "${k}" ] || { UI_ROW="${k}"; return 0; }; done ;;
    esac
  done
}

# ui_yes YES NO: two rows, the first is preselected
ui_yes() {
  ui_print ""
  UI_NOTE="" _ui_list "" "y $1" "n ${2:-No}"
  [ "${UI_ROW}" = y ]
}

# ui_pick TITLE ITEM... -> UI_CHOICE (index), 1 = shell
# UI_NOTE: lines below the items
# UI_EXTRA="z Snapshots;u Unlock more": further rows; UI_CHOICE is then that letter
ui_pick() {
  local title="$1" i=0 x
  local -a extra rows=()
  IFS=';' read -ra extra <<<"${UI_EXTRA:-}"
  shift
  for x in "$@"; do i=$((i + 1)); rows+=("${i} ${x}"); done
  _ui_list "${title}" "${rows[@]}" "${extra[@]}" "s Shell"
  case "${UI_ROW}" in
    s) return 1 ;;
    [0-9]*) UI_CHOICE=$((UI_ROW - 1)) ;;
    *) UI_CHOICE="${UI_ROW}" ;;
  esac
}

# The unlock screen: ui_unlock NAME CAN_TRUST CHECK_FUNCTION [LINE...]
# CHECK_FUNCTION gets the passphrase and tells whether it opens NAME.
# Sets UI_PASS and UI_ACTION: trust (unlock, remember this boot), once, menu.
# Returns 1 for the shell. UI_OTHER and UI_PLAIN offer to look elsewhere: 1, too, with
# UI_ACTION=other or plain, no passphrase asked.
ui_unlock() {
  local name="$1" can_trust="$2" check="$3" line prompt action
  local -a rows
  shift 3
  UI_PASS=""
  UI_ACTION=""
  action=once
  [ "${can_trust}" = 1 ] && action=trust

  ui_clear
  ui_print " $(ui_bold "${name}"): locked\n"
  for line in "$@"; do printf ' %s\n' "$(ui_clean "${line}")" >"${UI_TTY}"; done
  [ "$#" -eq 0 ] || ui_print ""
  while :; do
    case "${action}" in
      trust) prompt="Passphrase to boot and trust this state" ;;
      once) prompt="Passphrase to boot once" ;;
      menu) prompt="Passphrase to choose what to boot" ;;
    esac
    printf ' %s (Enter: other options): ' "${prompt}" >"${UI_TTY}"
    IFS= _ui_read -rs UI_PASS || return 1
    ui_print ""
    # an arrow at the prompt asks for the list, too
    case "${UI_PASS}" in "" | $'\033['* | $'\033O'*)
      UI_PASS=""
      ui_print ""
      rows=("o Boot once, without trusting this state" "m Choose the system and kernel")
      [ "${can_trust}" != 1 ] || rows=("t Boot and trust this state" "${rows[@]}")
      [ -z "${UI_PLAIN:-}" ] || rows+=("p Systems that are not encrypted")
      [ -z "${UI_OTHER:-}" ] || rows+=("a Another pool or LUKS")
      UI_NOTE="" _ui_list "" "${rows[@]}" "s Shell" "r Reboot"
      ui_print ""
      case "${UI_ROW}" in
        t) action=trust ;;
        o) action=once ;;
        m) action=menu ;;
        a) UI_ACTION=other; return 1 ;;
        p) UI_ACTION=plain; return 1 ;;
        r) sync; reboot -f; return 1 ;;
        *) return 1 ;;
      esac
      continue ;;
    esac
    printf ' Checking...' >"${UI_TTY}"
    if "${check}" "${UI_PASS}"; then
      ui_print " ok"
      UI_ACTION="${action}"
      return 0
    fi
    ui_print "\r $(ui_warn "Wrong passphrase.")"
  done
}

# text for whoever stands at a console, outside any login session
ui_consoles() {
  local c text
  text="$(printf '%s\n' "$*" | while IFS= read -r c; do printf '%s\r\n' "$(ui_clean "${c}")"; done)"
  for c in $(cat /sys/class/tty/console/active 2>/dev/null); do
    [ "${c}" = tty0 ] && c=tty1
    printf '\r\n%s\r\n' "${text}" 2>/dev/null >"/dev/${c}" || true
  done
}
