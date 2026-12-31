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
ui_pick() {
  local title="$1" i=0 item keys="" k
  shift
  ui_clear
  ui_print " $(ui_bold "${title}")\n"
  for item in "$@"; do
    i=$((i + 1))
    [ "${i}" -le 9 ] || break
    keys="${keys}${i}"
    ui_print "  $(ui_bold "${i}")  $(ui_clean "${item}" 76)"
  done
  ui_print "\n $(ui_bold Enter) 1   $(ui_bold s) shell"
  k="$(ui_key "${keys}s")"
  [ "${k}" != s ] || return 1
  UI_CHOICE=$((k - 1))
}

# The unlock screen: ui_unlock NAME CAN_TRUST CHECK_FUNCTION [LINE...]
# CHECK_FUNCTION gets the passphrase and tells whether it opens NAME.
# Sets UI_PASS and UI_ACTION: trust (unlock, remember this boot), once, menu.
# Returns 1 for the shell.
ui_unlock() {
  local name="$1" can_trust="$2" check="$3" line prompt action
  shift 3
  UI_PASS=""
  action=once
  [ "${can_trust}" = 1 ] && action=trust

  ui_clear
  ui_print " $(ui_bold "${name}") is locked\n"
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
      ui_print "\n $([ "${can_trust}" != 1 ] || printf '%s trust and boot   ' "$(ui_bold t)")$(ui_bold o) boot once   $(ui_bold m) boot menu   $(ui_bold s) shell   $(ui_bold r) reboot"
      case "$(ui_key "$([ "${can_trust}" != 1 ] || printf t)omsr")" in
        t) action=trust ;;
        o) action=once ;;
        m) action=menu ;;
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
