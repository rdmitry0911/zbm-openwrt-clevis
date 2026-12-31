#!/bin/bash
# Operator dialogue of zbm-openwrt-clevis, shared by the ZFS and the LUKS path.
#
# One screen per decision: what happened, what differs, one prompt. The usual
# answer is the passphrase (or Enter); everything else is behind an empty Enter.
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

# one key out of $1 (lower case); Enter gives the first one. Prints the key.
ui_key() {
  local keys="$1" k
  while :; do
    IFS= _ui_read -rsn1 k || { printf '%s' s; return 0; }
    k="${k,,}"
    [ -n "${k}" ] || k="${keys:0:1}"
    case "${keys}" in *"${k}"*) printf '%s' "${k}"; return 0 ;; esac
  done
}

# yes/no with Enter = yes
ui_yes() {
  ui_print "\n $(ui_bold Enter) $1   $(ui_bold n) ${2:-no}"
  [ "$(ui_key yn)" = y ]
}

# numbered choice, one key: ui_pick TITLE ITEM... -> UI_CHOICE (index), 1 = shell
# UI_NOTE: lines below the list
# UI_EXTRA="z snapshots;u unlock more": further keys; UI_CHOICE is then that letter
ui_pick() {
  local title="$1" first=0 i n keys k x
  local -a extra
  IFS=';' read -ra extra <<<"${UI_EXTRA:-}"
  shift
  n=$#
  while :; do
    ui_clear
    ui_print " $(ui_bold "${title}")\n"
    keys=""
    for ((i = 1; i <= 9 && first + i <= n; i++)); do
      keys="${keys}${i}"
      ui_print "  $(ui_bold "${i}")  $(ui_clean "${@:first + i:1}" 74 | sed 's/\\/\\\\/g')"
    done
    [ -z "${UI_NOTE:-}" ] || ui_print "\n${UI_NOTE//\\/}"
    k="\n"
    [ "${n}" -eq 0 ] || k="${k} $(ui_bold Enter) 1  "
    if [ $((n - first)) -gt 9 ]; then k="${k} $(ui_bold n) $((n - first - 9)) more  "; keys="${keys}n"
    elif [ "${first}" -gt 0 ]; then k="${k} $(ui_bold n) first page  "; keys="${keys}n"; fi
    for x in "${extra[@]}"; do k="${k} $(ui_bold "${x%% *}") ${x#* }  "; keys="${keys}${x%% *}"; done
    ui_print "${k} $(ui_bold s) shell"
    k="$(ui_key "${keys}s")"
    case "${k}" in
      s) return 1 ;;
      n) first=$((first + 9)); [ "${first}" -lt "${n}" ] || first=0 ;;
      [1-9]) UI_CHOICE=$((first + k - 1)); return 0 ;;
      *) UI_CHOICE="${k}"; return 0 ;;
    esac
  done
}

# The unlock screen: ui_unlock NAME CAN_TRUST CHECK_FUNCTION [LINE...]
# CHECK_FUNCTION gets the passphrase and tells whether it opens NAME.
# Sets UI_PASS and UI_ACTION: trust (unlock, remember this boot), once, menu.
# Returns 1 for the shell. With UI_OTHER set "a" is offered, too: UI_ACTION=other
# and 1, no passphrase asked.
ui_unlock() {
  local name="$1" can_trust="$2" check="$3" line prompt action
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
    printf ' %s (empty: other options): ' "${prompt}" >"${UI_TTY}"
    IFS= _ui_read -rs UI_PASS || return 1
    ui_print ""
    if [ -z "${UI_PASS}" ]; then
      ui_print "\n $([ "${can_trust}" != 1 ] || printf '%s trust and boot   ' "$(ui_bold t)")$(ui_bold o) boot once   $(ui_bold m) boot menu   $([ -z "${UI_OTHER:-}" ] || printf '%s another system   ' "$(ui_bold a)")$(ui_bold s) shell   $(ui_bold r) reboot"
      case "$(ui_key "$([ "${can_trust}" != 1 ] || printf t)om${UI_OTHER:+a}sr")" in
        t) action=trust ;;
        o) action=once ;;
        m) action=menu ;;
        a) UI_ACTION=other; return 1 ;;
        r) sync; reboot -f; return 1 ;;
        *) return 1 ;;
      esac
      continue
    fi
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
