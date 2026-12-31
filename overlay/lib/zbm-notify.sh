#!/bin/bash
# Log, boot options and the refusal notice of zbm-openwrt-clevis (ZFS and LUKS).

[ -n "${_ZBM_NOTIFY:-}" ] && return 0
_ZBM_NOTIFY=1

CLEVIS_HOOK_LOG="${CLEVIS_HOOK_LOG:-/tmp/load-key-clevis-hook.log}"

init_hook_log()
{
  : > "${CLEVIS_HOOK_LOG}" 2>/dev/null || true
  chmod 0600 "${CLEVIS_HOOK_LOG}" 2>/dev/null || true
}

log_hook()
{
  local level pri msg

  level="${1:-notice}"
  msg="${2:-}"

  [ -n "${msg}" ] || return 0
  printf '%s\n' "${msg}" >> "${CLEVIS_HOOK_LOG}" 2>/dev/null || true

  if command -v logger >/dev/null 2>&1; then
    logger -t zbm-clevis-hook -- "${msg}" 2>/dev/null || true
  fi

  case "${level}" in
    debug) pri=7 ;;
    info|notice) pri=6 ;;
    warn|warning) pri=4 ;;
    err|error) pri=3 ;;
    *) pri=5 ;;
  esac

  printf '<%s>%s\n' "${pri}" "[zbm-clevis-hook] ${msg}" >/dev/kmsg 2>/dev/null || true
}

kcl_get()
{
        local key value

        for key in "$@"; do
                case "$key" in
                        clevis.decrypt)
                                [ -n "${ZBM_CLEVIS_DECRYPT:-}" ] && { printf '%s' "${ZBM_CLEVIS_DECRYPT}"; return 0; }
                                ;;
                        clevis.store)
                                [ -n "${ZBM_CLEVIS_STORE:-}" ] && { printf '%s' "${ZBM_CLEVIS_STORE}"; return 0; }
                                ;;
                        clevis.file_location)
                                [ -n "${ZBM_CLEVIS_FILE_LOCATION:-}" ] && { printf '%s' "${ZBM_CLEVIS_FILE_LOCATION}"; return 0; }
                                ;;
                        clevis.pcr_ids)
                                [ -n "${ZBM_CLEVIS_PCR_IDS:-}" ] && { printf '%s' "${ZBM_CLEVIS_PCR_IDS}"; return 0; }
                                ;;
                        clevis.reseal_key_fwcfg)
                                [ -n "${ZBM_CLEVIS_RESEAL_KEY_FWCFG:-}" ] && { printf '%s' "${ZBM_CLEVIS_RESEAL_KEY_FWCFG}"; return 0; }
                                ;;
                        clevis.reseal_key_blockdev)
                                [ -n "${ZBM_CLEVIS_RESEAL_KEY_BLOCKDEV:-}" ] && { printf '%s' "${ZBM_CLEVIS_RESEAL_KEY_BLOCKDEV}"; return 0; }
                                ;;
                        clevis.host)
                                value="$(awk -v key="${key}" '
                                        {
                                                for (i = 1; i <= NF; i++) {
                                                        if ($i ~ ("^" key "=")) {
                                                                sub("^" key "=", "", $i)
                                                                print $i
                                                                exit
                                                        }
                                                }
                                        }
                                ' /proc/cmdline)"
                                [ -n "${value}" ] && { printf '%s' "${value}"; return 0; }
                                [ -n "${ZBM_HOST:-}" ] && { printf '%s' "${ZBM_HOST}"; return 0; }
                                ;;
                        clevis.tag)
                                [ -n "${ZBM_CLEVIS_TAG:-}" ] && { printf '%s' "${ZBM_CLEVIS_TAG}"; return 0; }
                                ;;
                        clevis.CHAT_ID)
                                [ -n "${ZBM_CLEVIS_CHAT_ID:-}" ] && { printf '%s' "${ZBM_CLEVIS_CHAT_ID}"; return 0; }
                                ;;
                        clevis.API_TOKEN)
                                [ -n "${ZBM_CLEVIS_API_TOKEN:-}" ] && { printf '%s' "${ZBM_CLEVIS_API_TOKEN}"; return 0; }
                                ;;
                esac

                value="$(awk -v key="${key}" '
                        {
                                for (i = 1; i <= NF; i++) {
                                        if ($i ~ ("^" key "=")) {
                                                sub("^" key "=", "", $i)
                                                print $i
                                                exit
                                        }
                                }
                        }
                ' /proc/cmdline)"
                [ -n "${value}" ] && { printf '%s' "${value}"; return 0; }
        done

        return 1
}

detect_host_name()
{
  local host

  host="$(kcl_get clevis.host owrt.host || true)"
  [ -n "${host}" ] || host="$(hostname 2>/dev/null || true)"
  [ -n "${host}" ] || host="$(uname -n 2>/dev/null || true)"
  printf '%s' "${host:-unknown-host}"
}

ignored_ifname()
{
  case "${1}" in
    lo|br-*|ifb*|sit*|tun*|tap*|veth*|docker*|virbr*)
      return 0
      ;;
  esac

  return 1
}

is_wireless_ifname()
{
  local ifn

  ifn="${1}"
  [ -d "/sys/class/net/${ifn}/wireless" ] && return 0
  [ -e "/sys/class/net/${ifn}/phy80211" ] && return 0
  return 1
}

discover_ethernet_ifname()
{
  local ifn

  for ifn in /sys/class/net/*; do
    ifn="${ifn##*/}"
    ignored_ifname "${ifn}" && continue
    is_wireless_ifname "${ifn}" && continue
    [ -e "/sys/class/net/${ifn}/device" ] || continue
    printf '%s\n' "${ifn}"
    return 0
  done

  return 1
}

discover_wireless_ifname()
{
  local ifn

  for ifn in /sys/class/net/*; do
    ifn="${ifn##*/}"
    ignored_ifname "${ifn}" && continue
    is_wireless_ifname "${ifn}" || continue
    printf '%s\n' "${ifn}"
    return 0
  done

  return 1
}

discover_ifname()
{
  discover_ethernet_ifname || discover_wireless_ifname
}

ip_for_ifname()
{
  local ifn

  ifn="${1}"
  [ -n "${ifn}" ] || return 1
  if command -v ip >/dev/null 2>&1; then
    ip -o -4 addr show dev "${ifn}" scope global 2>/dev/null | awk '
      {
        split($4, a, "/")
        print a[1]
        exit
      }
    '
  fi
}

detect_primary_ip()
{
  local ip target_if

  target_if="${ZBM_WAN_IFNAME:-${ZBM_NET_IFNAME:-}}"
  [ -n "${target_if}" ] || target_if="$(discover_ifname || true)"
  if command -v ip >/dev/null 2>&1; then
    if [ -n "${target_if}" ]; then
      ip="$(ip_for_ifname "${target_if}" || true)"
    fi
    if [ -z "${ip:-}" ]; then
      ip="$(ip -o -4 addr show up scope global 2>/dev/null | awk '
        $2 != "lo" {
          split($4, a, "/")
          print a[1]
          exit
        }
      ')"
    fi
  fi

  if [ -z "${ip:-}" ] && command -v ifconfig >/dev/null 2>&1; then
    ip="$(ifconfig 2>/dev/null | awk '
      /^[a-zA-Z0-9]/ { iface=$1; sub(/:$/, "", iface) }
      $1 == "inet" && iface != "lo" { print $2; exit }
      /inet addr:/ && iface != "lo" {
        sub(/^addr:/, "", $2)
        print $2
        exit
      }
    ')"
  fi

  printf '%s' "${ip:-unknown-ip}"
}

network_status_summary()
{
  local wan_if wwan_if wan_ip wwan_ip

  wan_if="${ZBM_WAN_IFNAME:-${ZBM_NET_IFNAME:-}}"
  if [ -z "${wan_if}" ] || [ ! -e "/sys/class/net/${wan_if}" ]; then
    wan_if="$(discover_ethernet_ifname || true)"
  fi

  wwan_if="${ZBM_WWAN_IFNAME:-${ZBM_WIFI_IFNAME:-}}"
  if [ -z "${wwan_if}" ] || [ ! -e "/sys/class/net/${wwan_if}" ]; then
    wwan_if="$(discover_wireless_ifname || true)"
  fi

  wan_ip="$(ip_for_ifname "${wan_if}" || true)"
  wwan_ip="$(ip_for_ifname "${wwan_if}" || true)"

  printf 'wan(%s)=%s wwan(%s)=%s' \
    "${wan_if:-absent}" "${wan_ip:-down}" \
    "${wwan_if:-absent}" "${wwan_ip:-down}"
}

apply_runtime_network_for_notify()
{
  [ "${ZBM_NOTIFY_NETWORK_APPLIED:-0}" = "1" ] && return 0
  ZBM_NOTIFY_NETWORK_APPLIED=1

  if [ -x /usr/bin/zbm-network-up ]; then
    if /usr/bin/zbm-network-up >>"${CLEVIS_HOOK_LOG}" 2>&1; then
      log_hook notice "telegram notify: runtime network reapplied from kcl"
    else
      log_hook warn "telegram notify: runtime network reapply failed"
    fi
  fi
}

wait_for_network()
{
  local tries ip

  tries="${1:-10}"
  while [ "${tries}" -gt 0 ]; do
    ip="$(detect_primary_ip)"
    if [ -n "${ip}" ] && [ "${ip}" != "unknown-ip" ]; then
      return 0
    fi
    sleep 1
    tries=$((tries - 1))
  done

  return 1
}

url_encode()
{
  local input output i char hex

  input="${1}"
  output=""

  LC_ALL=C
  for ((i = 0; i < ${#input}; i++)); do
    char="${input:i:1}"
    case "${char}" in
      [a-zA-Z0-9.~_-])
        output="${output}${char}"
        ;;
      *)
        printf -v hex '%02X' "'${char}"
        output="${output}%${hex}"
        ;;
    esac
  done

  printf '%s' "${output}"
}

send_telegram_message()
{
  local token chat text body rc response_file response_text stderr_file stderr_text client

  token="$(kcl_get clevis.API_TOKEN || true)"
  chat="$(kcl_get clevis.CHAT_ID || true)"
  text="${1}"

  [ -n "${token}" ] || {
    log_hook debug "telegram notify skipped: clevis.API_TOKEN is empty"
    return 0
  }
  [ -n "${chat}" ] || {
    log_hook debug "telegram notify skipped: clevis.CHAT_ID is empty"
    return 0
  }
  if command -v uclient-fetch >/dev/null 2>&1; then
    client="uclient-fetch"
  elif command -v wget >/dev/null 2>&1; then
    client="wget"
  else
    log_hook warn "telegram notify skipped: no HTTPS client is available in runtime"
    return 0
  fi

  apply_runtime_network_for_notify

  if wait_for_network 15; then
    log_hook notice "telegram notify: network became ready before send"
  else
    log_hook warn "telegram notify: network still not ready, trying ${client} anyway"
  fi

  body="chat_id=$(url_encode "${chat}")&text=$(url_encode "${text}")"
  response_file="$(mktemp)"
  stderr_file="$(mktemp)"
  "${client}" -q -O "${response_file}" --timeout=15 \
    --header='Content-Type: application/x-www-form-urlencoded' \
    --post-data="${body}" \
    "https://api.telegram.org/bot${token}/sendMessage" \
    2>"${stderr_file}"
  rc=$?

  response_text="$(tr '\n' ' ' < "${response_file}" 2>/dev/null | sed 's/[[:space:]]\+/ /g' | cut -c1-240)"
  stderr_text="$(tr '\n' ' ' < "${stderr_file}" 2>/dev/null | sed 's/[[:space:]]\+/ /g' | cut -c1-240)"
  rm -f "${response_file}"
  rm -f "${stderr_file}"

  if [ "${rc}" -eq 0 ]; then
    log_hook notice "telegram notify: ${client} rc=${rc}"
    [ -n "${response_text}" ] && log_hook debug "telegram notify response: ${response_text}"
    [ -n "${stderr_text}" ] && log_hook debug "telegram notify ${client} stderr: ${stderr_text}"
  else
    log_hook warn "telegram notify: ${client} rc=${rc}"
    [ -n "${response_text}" ] && log_hook warn "telegram notify response: ${response_text}"
    [ -n "${stderr_text}" ] && log_hook warn "telegram notify ${client} stderr: ${stderr_text}"
  fi
}

# Automatic start refused: one message to Telegram, the same to the consoles.
# zbm_refused NAME LINE...
zbm_refused()
{
  local name="$1" ip text line
  shift

  text="$(detect_host_name): ${name} did not start"
  for line in "$@"; do [ -z "${line}" ] || text="${text}
${line}"; done
  : >/run/zbm-refused
  apply_runtime_network_for_notify
  ip="$(detect_primary_ip)"
  [ "${ip}" = unknown-ip ] || text="${text}
Continue: ssh root@${ip}"
  log_hook warn "$(printf '%s' "${text}" | tr '\n' ';')"
  ui_consoles "${text}
Or press Enter here and log in."
  send_telegram_message "${text}"
}
