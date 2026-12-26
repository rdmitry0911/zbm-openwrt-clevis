#!/bin/bash

[ -r /etc/zfsbootmenu-kcl.env ] && source /etc/zfsbootmenu-kcl.env
[ -r /run/zbm-runtime/kcl.env ] && source /run/zbm-runtime/kcl.env

###############
### clevis hook
###############

#   Requirements:
#
# - OTB clevis (full set) and optionally dropbear packages are embedded in zfsbootmenu
# - latchset.clevis:decrypt=yes user property has to be added in advance to the encrypted dataset for automatic decryption
#   The value of this property should be authorized key for ssh login to zfsbootmenu as a root. 
#   Valid example: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIEhw5gGy/g9CM8PlB23Ag1RMgPfUoXu2tKELP9FIOcK4 rdmitry0911@gmail.com"
#   These properties are used to configure root ssh accsess to ZBM. I use this way of passing dropbear config to avoid rebuilding of ZBM 
#   for running on another host. In case there is no need to access ZBM via ssh these properties are not needed
# - /boot directory should reside inside the encrypted dataset
# - keylocation of the encrypted dataset should be set to file:///some/file Valid example: file:///etc/zfs/keys/rpool.key and this file
#   should be embedded to initramfs of the target system. It is safe as initramfs  is located in encrypted /boot directory (see ove note)
# - To avoid conflicts with existing files in ZBM, it is a good idea to create a subfolder in /etc/zfs and put a keyfile there with 
#   unique name
#
#
# The logic of the module is this:
# - Before asking the passphrase in zfsbootmenu this module checks if the volume is eligable for automatic unlocking
# - if yes, it
#       1. Trys to decrypt the passphrase stored in a special property in encrypted format. The script uses clevis and tpm2 for that
#       2. In case of failure it asks the user a passphrase and check if it is valid
#       3. Valid passphrase is stored in clear text in keylocation (in fact in RAM) and in encrypted format bound to tpm2 in a special
#          user property latchset.clevis:jwe of the encrypted dataset for next boots
# - Then module returns the control back to ZBM
#
# arg1: ZFS filesystem
# prints: nothing
# asks: passphrase
# returns: 0 on success, 1 on failure
#

CLEVIS_CHECK_1=""
CLEVIS_CHECK_4=""
CLEVIS_CHECK_5=""
CLEVIS_CHECK_7=""
CLEVIS_CHECK_9=""
CLEVIS_HOOK_LOG=/tmp/load-key-clevis-hook.log
CLEVIS_EFIVAR_GUID="55555555-5555-5555-5555-555555555555"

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

clevis_decrypt_to_file()
{
  local payload="$1"
  local outfile="$2"

  printf '%s' "${payload}" | clevis decrypt > "${outfile}" 2>>"${CLEVIS_HOOK_LOG}"
}

clevis_decrypt_check()
{
  local payload="$1"

  printf '%s' "${payload}" | clevis decrypt > /dev/null 2>>"${CLEVIS_HOOK_LOG}"
}

zfs_load_key_check_file()
{
  local dataset="$1"
  local path="$2"

  zfs load-key -L "file://${path}" -n "${dataset}" > /dev/null 2>>"${CLEVIS_HOOK_LOG}"
}

zfs_load_key_check_prompt()
{
  local dataset="$1"
  local pass="$2"

  printf '%s' "${pass}" | zfs load-key -n -L prompt "${dataset}" > /dev/null 2>>"${CLEVIS_HOOK_LOG}"
}

keyfile_marker()
{
  local path="$1"
  local tag

  tag="$(printf '%s' "${path}" | sed 's#[^A-Za-z0-9_.-]#_#g')"
  printf '/tmp/clevis-keyfile-created.%s' "${tag}"
}

mark_keyfile_created()
{
  local path="$1"

  : > "$(keyfile_marker "${path}")" 2>/dev/null || true
}

keyfile_created_by_hook()
{
  local path="$1"

  [ -e "$(keyfile_marker "${path}")" ]
}

dataset_encryption_root()
{
  local dataset="$1"
  local root

  root="$(zfs get -H -o value encryptionroot "${dataset}" 2>/dev/null || true)"
  if [[ -n "${root}" && "${root}" != "-" ]]; then
    printf '%s' "${root}"
    return 0
  fi

  return 1
}

target_matches_unlock_dataset()
{
  local unlock_dataset="$1"
  local target="$2"
  local target_root

  [[ -n "${target}" && "${target}" != "-" ]] || return 1
  [[ "${target}" == "${unlock_dataset}" ]] && return 0

  target_root="$(dataset_encryption_root "${target}" || true)"
  [[ -n "${target_root}" && "${target_root}" == "${unlock_dataset}" ]]
}

unlock_dataset_is_boot_target()
{
  local unlock_dataset="$1"
  local target seen

  seen=""
  for target in "${ZBM_AUTO_BOOTFS:-}" "${ZBM_ZFSBOOTMENU_BOOTFS:-}" "${BOOTFS:-}" "${zbm_prefer_bootfs:-}"; do
    [[ -n "${target}" && "${target}" != "-" ]] || continue
    case " ${seen} " in
      *" ${target} "*) continue ;;
    esac
    target_matches_unlock_dataset "${unlock_dataset}" "${target}" && return 0
    seen="${seen} ${target}"
  done

  return 1
}

unlock_dataset_has_local_clevis_decrypt()
{
  local unlock_dataset="$1"
  local value

  value="$(zfs get -H -p -o value latchset.clevis:decrypt -s local "${unlock_dataset}" 2>/dev/null || true)"
  case "${value,,}" in
    yes|y|true|t|1|on)
      return 0
      ;;
  esac

  return 1
}

unlock_dataset_clevis_allowed()
{
  local unlock_dataset="$1"

  unlock_dataset_has_local_clevis_decrypt "${unlock_dataset}" && return 0
  unlock_dataset_is_boot_target "${unlock_dataset}" && return 0

  return 1
}

pcr_check_status()
{
  local payload="$1"

  [ -n "${payload}" ] || {
    printf '%s' '-'
    return 0
  }

  if clevis_decrypt_check "${payload}"; then
    printf '%s' 'OK'
  else
    printf '%s' 'FAIL'
  fi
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

pcr_status_summary()
{
  printf '1=%s 4=%s 5=%s 7=%s 9=%s' \
    "${CLEVIS_CHECK_1:--}" \
    "${CLEVIS_CHECK_4:--}" \
    "${CLEVIS_CHECK_5:--}" \
    "${CLEVIS_CHECK_7:--}" \
    "${CLEVIS_CHECK_9:--}"
}

failed_pcr_list()
{
  local configured item status out

  configured="$(kcl_get clevis.pcr_ids || printf '1,4,5,7,9')"
  out=""

  OLDIFS="${IFS}"
  IFS=', '
  for item in ${configured}; do
    case "${item}" in
      1) status="${CLEVIS_CHECK_1:--}" ;;
      4) status="${CLEVIS_CHECK_4:--}" ;;
      5) status="${CLEVIS_CHECK_5:--}" ;;
      7) status="${CLEVIS_CHECK_7:--}" ;;
      9) status="${CLEVIS_CHECK_9:--}" ;;
      *) status="-" ;;
    esac
    if [ "${status}" = "FAIL" ]; then
      [ -z "${out}" ] && out="${item}" || out="${out},${item}"
    fi
  done
  IFS="${OLDIFS}"

  printf '%s' "${out:-none}"
}

notify_autoboot_failure()
{
  local dataset reason host ip network msg pcr_ids pcr_status pcr_failed

  is_manual_phase && return 0

  dataset="${1}"
  reason="${2}"
  apply_runtime_network_for_notify
  host="$(detect_host_name)"
  ip="$(detect_primary_ip)"
  network="$(network_status_summary)"
  pcr_ids="$(kcl_get clevis.pcr_ids || printf '1,4,5,7,9')"
  pcr_status="$(pcr_status_summary)"
  pcr_failed="$(failed_pcr_list)"
  msg="Clevis auto-unlock failed on ${host}
IP: ${ip}
Network: ${network}
Dataset: ${dataset}
Reason: ${reason}
Configured PCRs: ${pcr_ids}
PCR status: ${pcr_status}
Failed PCRs: ${pcr_failed}"

  send_telegram_message "${msg}"
}

get_fs_value()
{
        fs="$1"
        value=$2

        zfs get -H -ovalue "$value" "$fs" 2> /dev/null
}

store_clevis_jwe_zfs()
{
  local dataset="$1"

  zfs set latchset.clevis:jwe="$(cat /tmp/clevis_zfs.jwe)" "$dataset" || return 1
  zfs set latchset.clevis:jwe_1="$(cat /tmp/clevis_zfs_1.jwe)" "$dataset" || return 1
  zfs set latchset.clevis:jwe_4="$(cat /tmp/clevis_zfs_4.jwe)" "$dataset" || return 1
  zfs set latchset.clevis:jwe_5="$(cat /tmp/clevis_zfs_5.jwe)" "$dataset" || return 1
  zfs set latchset.clevis:jwe_7="$(cat /tmp/clevis_zfs_7.jwe)" "$dataset" || return 1
  zfs set latchset.clevis:jwe_9="$(cat /tmp/clevis_zfs_9.jwe)" "$dataset" || return 1
}

seal_clevis_jwe_files()
{
  local secret="$1"
  local pcr_ids="$2"
  local rc=0
  local file

  rm -f /tmp/clevis_zfs.jwe \
    /tmp/clevis_zfs_1.jwe \
    /tmp/clevis_zfs_4.jwe \
    /tmp/clevis_zfs_5.jwe \
    /tmp/clevis_zfs_7.jwe \
    /tmp/clevis_zfs_9.jwe

  printf '%s' "$secret" | clevis encrypt tpm2 "{\"pcr_ids\":\"${pcr_ids}\",\"pcr_bank\":\"sha256\"}" > /tmp/clevis_zfs.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1
  printf '%s' "OK" | clevis encrypt tpm2 '{"pcr_ids":"1","pcr_bank":"sha256"}' > /tmp/clevis_zfs_1.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1
  printf '%s' "OK" | clevis encrypt tpm2 '{"pcr_ids":"4","pcr_bank":"sha256"}' > /tmp/clevis_zfs_4.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1
  printf '%s' "OK" | clevis encrypt tpm2 '{"pcr_ids":"5","pcr_bank":"sha256"}' > /tmp/clevis_zfs_5.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1
  printf '%s' "OK" | clevis encrypt tpm2 '{"pcr_ids":"7","pcr_bank":"sha256"}' > /tmp/clevis_zfs_7.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1
  printf '%s' "OK" | clevis encrypt tpm2 '{"pcr_ids":"9","pcr_bank":"sha256"}' > /tmp/clevis_zfs_9.jwe 2>>"${CLEVIS_HOOK_LOG}" || rc=1

  if [[ "$rc" != "0" ]]; then
    rm -f /tmp/clevis_zfs.jwe \
      /tmp/clevis_zfs_1.jwe \
      /tmp/clevis_zfs_4.jwe \
      /tmp/clevis_zfs_5.jwe \
      /tmp/clevis_zfs_7.jwe \
      /tmp/clevis_zfs_9.jwe
    return 1
  fi

  for file in /tmp/clevis_zfs.jwe \
    /tmp/clevis_zfs_1.jwe \
    /tmp/clevis_zfs_4.jwe \
    /tmp/clevis_zfs_5.jwe \
    /tmp/clevis_zfs_7.jwe \
    /tmp/clevis_zfs_9.jwe; do
    [ -s "$file" ] || return 1
  done
}

ensure_efivarfs()
{
  if ! grep -q '[[:space:]]efivarfs$' /proc/filesystems 2>/dev/null; then
    modpath="/lib/modules/$(uname -r)/efivarfs.ko"
    [ -f "${modpath}" ] && insmod "${modpath}" >/dev/null 2>&1 || true
  fi
  mkdir -p /sys/firmware/efi/efivars
  if ! awk '$2 == target { found=1 } END { exit !found }' target="/sys/firmware/efi/efivars" /proc/mounts; then
    mount -t efivarfs efivarfs /sys/firmware/efi/efivars || return 1
  fi
}

read_efivar_payload()
{
  local name="$1"
  local guid var path

  if [ "${#name}" -gt 37 ] && [ "${name:36:1}" = "-" ]; then
    guid="${name:0:36}"
    var="${name:37}"
    path="/sys/firmware/efi/efivars/${var}-${guid}"
    if [ -r "${path}" ]; then
      # efivarfs stores 4 little-endian attribute bytes before the payload.
      dd if="${path}" bs=1 skip=4 2>/dev/null | tr -d '\000'
      return 0
    fi
  fi

  efivar -n "${name}" -p 2>/dev/null | awk -F'|' '
    {
      field=$2
      gsub(/^[[:space:]]+/, "", field)
      gsub(/[[:space:]]+$/, "", field)
      aggr=aggr field
    }
    END {
      print aggr
    }
  '
}

# The seal's name. clevis.tag names it instead of the encryption root: two
# boot entries on one pool (two systems side by side) each keep a seal of
# their own, which the other entry's reseal never overwrites.
clevis_store_tag()
{
  local dataset="$1"
  local tag

  tag="$(kcl_get clevis.tag || true)"
  [ -n "${tag}" ] || tag="${dataset}"
  printf '%s' "${tag}" | sed 's/[^A-Za-z0-9_.-]/_/g'
}

# The generic seal (ClevisJWE, Clevis.JWE) is shared by every entry: an entry
# with clevis.tag leaves it to the others.
clevis_writes_generic()
{
  [ -z "$(kcl_get clevis.tag || true)" ]
}

efivar_jwe_name()
{
  local dataset="$1"
  local suffix="${2:-}"
  local tag

  tag="$(clevis_store_tag "${dataset}")"
  printf '%s-ClevisJWE_%s%s' "${CLEVIS_EFIVAR_GUID}" "${tag}" "${suffix}"
}

generic_efivar_jwe_name()
{
  local suffix="${1:-}"

  printf '%s-ClevisJWE%s' "${CLEVIS_EFIVAR_GUID}" "${suffix}"
}

read_efivar_payload_for()
{
  local dataset="$1"
  local suffix="${2:-}"
  local value

  value="$(read_efivar_payload "$(efivar_jwe_name "${dataset}" "${suffix}")")"
  if [ -n "${value}" ]; then
    printf '%s' "${value}"
    return 0
  fi

  read_efivar_payload "$(generic_efivar_jwe_name "${suffix}")"
}

efivar_jwe_scan_name_allowed()
{
  local var="$1"

  case "${var}" in
    ClevisJWE|ClevisJWE_*)
      ;;
    *)
      return 1
      ;;
  esac

  case "${var}" in
    ClevisJWE_1|ClevisJWE_4|ClevisJWE_5|ClevisJWE_7|ClevisJWE_9|*_1|*_4|*_5|*_7|*_9)
      return 1
      ;;
  esac

  return 0
}

list_efivar_jwe_candidate_names()
{
  local dataset="$1"
  local name path base var seen

  seen=""

  for name in "$(efivar_jwe_name "${dataset}")" "$(generic_efivar_jwe_name)"; do
    case " ${seen} " in
      *" ${name} "*) continue ;;
    esac
    printf '%s\n' "${name}"
    seen="${seen} ${name}"
  done

  for path in /sys/firmware/efi/efivars/ClevisJWE*-"${CLEVIS_EFIVAR_GUID}"; do
    [ -e "${path}" ] || continue
    base="${path##*/}"
    var="${base%-${CLEVIS_EFIVAR_GUID}}"
    efivar_jwe_scan_name_allowed "${var}" || continue
    name="${CLEVIS_EFIVAR_GUID}-${var}"
    case " ${seen} " in
      *" ${name} "*) continue ;;
    esac
    printf '%s\n' "${name}"
    seen="${seen} ${name}"
  done
}

unlock_efi_jwe_to_file()
{
  local dataset="$1"
  local outfile="$2"
  local name payload label

  while IFS= read -r name; do
    [ -n "${name}" ] || continue
    payload="$(read_efivar_payload "${name}")"
    [ -n "${payload}" ] || continue

    if clevis_decrypt_to_file "${payload}" "${outfile}" && zfs_load_key_check_file "${dataset}" "${outfile}"; then
      label="${name#${CLEVIS_EFIVAR_GUID}-}"
      log_hook notice "clevis EFI JWE unlock succeeded from ${label}"
      return 0
    fi

    rm -f "${outfile}"
  done < <(list_efivar_jwe_candidate_names "${dataset}")

  return 1
}

has_efivar_jwe_payload_for()
{
  local dataset="$1"
  local name

  while IFS= read -r name; do
    [ -n "${name}" ] || continue
    [ -n "$(read_efivar_payload "${name}")" ] && return 0
  done < <(list_efivar_jwe_candidate_names "${dataset}")

  return 1
}

write_single_efivar_payload()
{
  local name="$1"
  local src="$2"

  efivar -n "${name}" --write -f "${src}"
}

write_efivar_payload_for()
{
  local dataset="$1"
  local src="$2"
  local suffix="${3:-}"
  local rc

  rc=0
  write_single_efivar_payload "$(efivar_jwe_name "${dataset}" "${suffix}")" "${src}" || rc=1
  if clevis_writes_generic; then
    write_single_efivar_payload "$(generic_efivar_jwe_name "${suffix}")" "${src}" || rc=1
  fi
  return "${rc}"
}

mounted_path_for_device()
{
  local dev="$1"
  local realdev src mnt rest realsrc

  realdev="$(readlink -f "${dev}" 2>/dev/null || printf '%s' "${dev}")"
  while read -r src mnt rest; do
    realsrc="$(readlink -f "${src}" 2>/dev/null || printf '%s' "${src}")"
    [ "${realsrc}" = "${realdev}" ] || continue
    printf '%s' "${mnt}"
    return 0
  done < /proc/mounts

  return 1
}

mount_options_for_path()
{
  local path="$1"
  awk -v path="${path}" '$2 == path { print $4; exit }' /proc/mounts
}

mount_jwe_store()
{
  local spec="$1"
  local mode="${2:-rw}"
  local dev dir mounted opts

  IFS=':' read -r dev dir <<< "${spec}"
  [ -n "${dev}" ] || return 1

  ZBM_CLEVIS_STORE_DEV="${dev}"
  ZBM_CLEVIS_STORE_DIR="${dir#/}"
  ZBM_CLEVIS_STORE_MNT="/tmp/jwe_mount"
  ZBM_CLEVIS_STORE_OWN_MOUNT=1
  ZBM_CLEVIS_STORE_REMOUNT_RO=0

  mounted="$(mounted_path_for_device "${ZBM_CLEVIS_STORE_DEV}" || true)"
  if [ -n "${mounted}" ]; then
    ZBM_CLEVIS_STORE_MNT="${mounted}"
    ZBM_CLEVIS_STORE_OWN_MOUNT=0
  else
    mkdir -p "${ZBM_CLEVIS_STORE_MNT}"
    mount -t vfat "${ZBM_CLEVIS_STORE_DEV}" "${ZBM_CLEVIS_STORE_MNT}" || return 1
  fi

  if [ "${mode}" = "rw" ]; then
    opts="$(mount_options_for_path "${ZBM_CLEVIS_STORE_MNT}")"
    case ",${opts}," in
      *,ro,*) ZBM_CLEVIS_STORE_REMOUNT_RO=1 ;;
    esac
    mount -o rw,remount "${ZBM_CLEVIS_STORE_MNT}" >/dev/null 2>&1 || true
    [ -n "${ZBM_CLEVIS_STORE_DIR}" ] && mkdir -p "${ZBM_CLEVIS_STORE_MNT}/${ZBM_CLEVIS_STORE_DIR}"
  else
    mount -o ro,remount "${ZBM_CLEVIS_STORE_MNT}" >/dev/null 2>&1 || true
  fi
}

umount_jwe_store()
{
  sync >/dev/null 2>&1 || true
  if [ "${ZBM_CLEVIS_STORE_OWN_MOUNT:-1}" = "1" ] && awk '$2 == target { found=1 } END { exit !found }' target="${ZBM_CLEVIS_STORE_MNT:-/tmp/jwe_mount}" /proc/mounts; then
    umount /tmp/jwe_mount >/dev/null 2>&1 || true
  elif [ "${ZBM_CLEVIS_STORE_REMOUNT_RO:-0}" = "1" ] && [ -n "${ZBM_CLEVIS_STORE_MNT:-}" ]; then
    mount -o ro,remount "${ZBM_CLEVIS_STORE_MNT}" >/dev/null 2>&1 || true
  fi
  [ "${ZBM_CLEVIS_STORE_OWN_MOUNT:-1}" = "1" ] && rm -rf /tmp/jwe_mount
  unset ZBM_CLEVIS_STORE_OWN_MOUNT ZBM_CLEVIS_STORE_REMOUNT_RO ZBM_CLEVIS_STORE_MNT ZBM_CLEVIS_STORE_DIR ZBM_CLEVIS_STORE_DEV
}

read_jwe_store_file()
{
  local name="$1"
  local path="${ZBM_CLEVIS_STORE_MNT}"

  [ -n "${ZBM_CLEVIS_STORE_DIR:-}" ] && path="${path}/${ZBM_CLEVIS_STORE_DIR}"
  cat "${path}/${name}"
}

jwe_store_filename()
{
  local dataset="$1"
  local suffix="${2:-}"
  local tag

  tag="$(clevis_store_tag "${dataset}")"
  printf 'Clevis.%s.JWE%s' "${tag}" "${suffix}"
}

read_jwe_store_dataset_file()
{
  local dataset="$1"
  local suffix="${2:-}"
  local name

  name="$(jwe_store_filename "${dataset}" "${suffix}")"
  if [ -r "${ZBM_CLEVIS_STORE_MNT}${ZBM_CLEVIS_STORE_DIR:+/${ZBM_CLEVIS_STORE_DIR}}/${name}" ]; then
    read_jwe_store_file "${name}"
    return 0
  fi

  read_jwe_store_file "Clevis.JWE${suffix}"
}

jwe_store_path()
{
  local path="${ZBM_CLEVIS_STORE_MNT}"

  [ -n "${ZBM_CLEVIS_STORE_DIR:-}" ] && path="${path}/${ZBM_CLEVIS_STORE_DIR}"
  printf '%s' "${path}"
}

unlock_vfat_jwe_to_file()
{
  local dataset="$1"
  local outfile="$2"
  local store="$3"
  local path name payload label

  mount_jwe_store "${store}" ro || return 1
  path="$(jwe_store_path)"

  for name in "$(jwe_store_filename "${dataset}")" "Clevis.JWE"; do
    [ -r "${path}/${name}" ] || continue
    payload="$(read_jwe_store_file "${name}" || true)"
    [ -n "${payload}" ] || continue

    if clevis_decrypt_to_file "${payload}" "${outfile}" && zfs_load_key_check_file "${dataset}" "${outfile}"; then
      label="${name}"
      log_hook notice "clevis VFAT JWE unlock succeeded from ${label}"
      umount_jwe_store
      return 0
    fi

    rm -f "${outfile}"
  done

  umount_jwe_store
  return 1
}

write_jwe_store_file()
{
  local src="$1"
  local name="$2"
  local path="${ZBM_CLEVIS_STORE_MNT}"

  [ -n "${ZBM_CLEVIS_STORE_DIR:-}" ] && path="${path}/${ZBM_CLEVIS_STORE_DIR}"
  cp "${src}" "${path}/${name}"
}

write_jwe_store_dataset_file()
{
  local dataset="$1"
  local src="$2"
  local suffix="${3:-}"

  write_jwe_store_file "${src}" "$(jwe_store_filename "${dataset}" "${suffix}")"
}

write_jwe_store_generic_file()
{
  local src="$1"
  local suffix="${2:-}"

  clevis_writes_generic || return 0
  write_jwe_store_file "${src}" "Clevis.JWE${suffix}"
}

with_rw_pool()
{
  local pool="$1"
  local ro_state rc=0 flipped=0
  local import_args
  shift

  ro_state="$(zpool get -H -p -o value readonly "$pool" 2>/dev/null || true)"
  if [[ "$ro_state" == "on" ]]; then
    zpool export "$pool" || return 1
    import_args=( -N -o readonly=off )
    [[ "${import_policy:-}" == "force" ]] && import_args+=( -f )
    zpool import "${import_args[@]}" "$pool" || return 1
    flipped=1
  fi

  "$@" || rc=$?

  if [[ "$flipped" == "1" ]]; then
    zpool export "$pool" || true
    zpool import -N -o readonly=on "$pool" || true
  fi

  return "$rc"
}

is_auto_phase()
{
  [ "${ZBM_AUTO_BOOT:-0}" = "1" ] && return 0
  [ "${ZBM_MODE:-}" = "auto" ] && return 0
  [ -e /run/zbm-autoboot.pending ] && [ ! -e /run/zbm-autoboot.done ]
}

is_manual_phase()
{
  ! is_auto_phase && [ -e /run/zbm-autoboot.done ]
}

reset_pcr_statuses()
{
  CLEVIS_CHECK_1="-"
  CLEVIS_CHECK_4="-"
  CLEVIS_CHECK_5="-"
  CLEVIS_CHECK_7="-"
  CLEVIS_CHECK_9="-"
}

populate_pcr_statuses()
{
  local dataset="$1"
  local store="$2"
  local store_path="${3:-}"

  reset_pcr_statuses

  if [[ "$store" == "zfs" ]]; then
    CLEVIS_CHECK_1="$(zfs get -H -p -o value latchset.clevis:jwe_1 -s local "$dataset" 2>/dev/null || true)"
    CLEVIS_CHECK_4="$(zfs get -H -p -o value latchset.clevis:jwe_4 -s local "$dataset" 2>/dev/null || true)"
    CLEVIS_CHECK_5="$(zfs get -H -p -o value latchset.clevis:jwe_5 -s local "$dataset" 2>/dev/null || true)"
    CLEVIS_CHECK_7="$(zfs get -H -p -o value latchset.clevis:jwe_7 -s local "$dataset" 2>/dev/null || true)"
    CLEVIS_CHECK_9="$(zfs get -H -p -o value latchset.clevis:jwe_9 -s local "$dataset" 2>/dev/null || true)"
  elif [[ "$store" == "efi" ]]; then
    ensure_efivarfs || return 1
    CLEVIS_CHECK_1="$(read_efivar_payload_for "$dataset" "_1")"
    CLEVIS_CHECK_4="$(read_efivar_payload_for "$dataset" "_4")"
    CLEVIS_CHECK_5="$(read_efivar_payload_for "$dataset" "_5")"
    CLEVIS_CHECK_7="$(read_efivar_payload_for "$dataset" "_7")"
    CLEVIS_CHECK_9="$(read_efivar_payload_for "$dataset" "_9")"
  elif [[ "$store" == "vfat" ]]; then
    [ -n "${store_path}" ] || return 1
    mount_jwe_store "$store_path" ro || return 1
    CLEVIS_CHECK_1="$(read_jwe_store_dataset_file "$dataset" "_1" 2>/dev/null || true)"
    CLEVIS_CHECK_4="$(read_jwe_store_dataset_file "$dataset" "_4" 2>/dev/null || true)"
    CLEVIS_CHECK_5="$(read_jwe_store_dataset_file "$dataset" "_5" 2>/dev/null || true)"
    CLEVIS_CHECK_7="$(read_jwe_store_dataset_file "$dataset" "_7" 2>/dev/null || true)"
    CLEVIS_CHECK_9="$(read_jwe_store_dataset_file "$dataset" "_9" 2>/dev/null || true)"
    umount_jwe_store
  fi

  CLEVIS_CHECK_1="$(pcr_check_status "$CLEVIS_CHECK_1")"
  CLEVIS_CHECK_4="$(pcr_check_status "$CLEVIS_CHECK_4")"
  CLEVIS_CHECK_5="$(pcr_check_status "$CLEVIS_CHECK_5")"
  CLEVIS_CHECK_7="$(pcr_check_status "$CLEVIS_CHECK_7")"
  CLEVIS_CHECK_9="$(pcr_check_status "$CLEVIS_CHECK_9")"
}

read_reseal_key_fwcfg()
{
  local dataset="$1"
  local spec path pass

  spec="$(kcl_get clevis.reseal_key_fwcfg owrt.clevis_reseal_key_fwcfg || true)"
  [ -n "${spec}" ] || return 1
  case "${spec}" in
    *..*)
      log_hook warn "fw_cfg reseal key path is invalid"
      return 1
      ;;
  esac

  path="/sys/firmware/qemu_fw_cfg/by_name/${spec}/raw"
  if [ ! -r "${path}" ]; then
    log_hook warn "fw_cfg reseal key is not readable: ${spec}"
    return 1
  fi

  pass="$(tr -d '\000' < "${path}")"
  pass="${pass%$'\r'}"
  [ -n "${pass}" ] || {
    log_hook warn "fw_cfg reseal key is empty"
    return 1
  }

  if zfs_load_key_check_prompt "${dataset}" "${pass}"; then
    log_hook notice "using fw_cfg reseal key for ${dataset}"
    printf '%s' "${pass}"
    return 0
  fi

  log_hook warn "fw_cfg reseal key failed ZFS verification for ${dataset}"
  return 1
}

read_reseal_key_blockdev()
{
  local dataset="$1"
  local dev pass

  dev="$(kcl_get clevis.reseal_key_blockdev owrt.clevis_reseal_key_blockdev || true)"
  [ -n "${dev}" ] || return 1
  case "${dev}" in
    /dev/*) ;;
    *)
      log_hook warn "reseal key block device path is invalid"
      return 1
      ;;
  esac

  if [ ! -b "${dev}" ]; then
    log_hook warn "reseal key block device is not available: ${dev}"
    return 1
  fi

  pass="$(dd if="${dev}" bs=4096 count=1 2>/dev/null | tr -d '\000')"
  pass="${pass%$'\r'}"
  [ -n "${pass}" ] || {
    log_hook warn "reseal key block device is empty"
    return 1
  }

  if zfs_load_key_check_prompt "${dataset}" "${pass}"; then
    log_hook notice "using block-device reseal key for ${dataset}"
    printf '%s' "${pass}"
    return 0
  fi

  log_hook warn "block-device reseal key failed ZFS verification for ${dataset}"
  return 1
}

read_reseal_key_unattended()
{
  local dataset="$1"

  read_reseal_key_fwcfg "${dataset}" || read_reseal_key_blockdev "${dataset}"
}

reseal_data_set()
{
  PCR_IDS="$(kcl_get clevis.pcr_ids || printf '1,4,5,7,9')"

  echo >&2
  echo "Automatic clevis unlock failed for ${1}." >&2
  echo "PCR status: 1=${CLEVIS_CHECK_1} 4=${CLEVIS_CHECK_4} 5=${CLEVIS_CHECK_5} 7=${CLEVIS_CHECK_7} 9=${CLEVIS_CHECK_9}" >&2
  echo "Configured PCRs: ${PCR_IDS}" >&2
  read -r -p "Reseal password [yes/no]: " SRESEAL
  seq=3
  if [[ "$SRESEAL" == "yes" || "$SRESEAL" == "y" ]]; then
    while [[ "$seq" -gt 0 ]]
    do
      read -r -s -p "Enter ZFS password for ${1} (${seq} attempt(s) left): " PASS
      echo >&2
      zfs_load_key_check_prompt "$1" "$PASS"
      res=$?
      if [[ "$res" == "0" ]]; then
        seq=0
      else
        seq=$((seq - 1))
        PASS=""
      fi
    done
    echo "$PASS"
    return 0
  else
    # In fact we don't want to reseal
    echo ""
    return 1
  fi
}

load_key_clevis() {

  dataset_for_clevis_unlock="$1"
  unlock_dataset="$dataset_for_clevis_unlock"
  zdebug "Processing dataset $dataset_for_clevis_unlock"

  encryption_root="$(zfs get -H -o value encryptionroot "$dataset_for_clevis_unlock" 2>/dev/null || true)"
  if [[ -n "$encryption_root" && "$encryption_root" != "-" && "$encryption_root" != "$dataset_for_clevis_unlock" ]]; then
    unlock_dataset="$encryption_root"
    zdebug "Using encryption root $unlock_dataset for dataset $dataset_for_clevis_unlock"
  fi

  init_hook_log
  reset_pcr_statuses
  CLEVIS_CHECK="$(kcl_get clevis.decrypt || true)"
  if [[ "$CLEVIS_CHECK" == "yes" ]]; then
    if ! unlock_dataset_clevis_allowed "${unlock_dataset}"; then
      zdebug "Skipping clevis unlock for non-boot dataset $unlock_dataset"
      return 2
    fi
    zdebug "Found dataset for clevis unlocking: $unlock_dataset"
    KEYLOCATION="$(get_fs_value "${unlock_dataset}" keylocation)" || KEYLOCATION=
    KEYFILE="${KEYLOCATION#file://}"
    # osx-over-proxmox handover (osxpve.handover=efi|kexec): the pool keeps
    # keylocation=prompt (its system also boots directly, the initramfs lies on
    # an unencrypted ESP); the key unlocked here goes to tmpfs, the hook loads it
    # itself (below), and osxpve-handover seals it again for the next boot (efi)
    # or osxpve-kexec-initrd hands it to the system's initramfs in memory (kexec)
    case "$(kcl_get osxpve.handover || true)" in efi|kexec) handover_mode=1 ;; *) handover_mode= ;; esac
    if [ "${KEYLOCATION}" = "prompt" ] && [ -n "${handover_mode}" ]; then
      mkdir -p /run/osxpve-handover && chmod 0700 /run/osxpve-handover
      KEYFILE=/run/osxpve-handover/key
      KEYLOCATION="file://${KEYFILE}"
      HANDOVER_KEYFILE=1
    fi
	    if [ "${KEYLOCATION}" = "${KEYFILE}" ] || [ -z "${KEYFILE}" ]; then
	        # That's not us
	        zwarn "keylocation is not file while clevis unlock is set for dataset $unlock_dataset"
	        notify_autoboot_failure "$unlock_dataset" "keylocation is not file-backed"
	        return 0
	    fi
	    KEYSTATUS="$(zfs get -H -p -o value keystatus -s none "$unlock_dataset")"
	    if [[ "$KEYSTATUS" != "unavailable" ]]; then
	      return 0
	    fi
	    if [ -f "${KEYFILE}" ]; then
	      if keyfile_created_by_hook "${KEYFILE}" && zfs_load_key_check_file "$unlock_dataset" "${KEYFILE}"; then
	        return 0
	      fi
	      zwarn "Key filename $KEYLOCATION in keylocation property for dataset $unlock_dataset conflicts with existing file in ZBM. Please change it"
	      notify_autoboot_failure "$unlock_dataset" "keylocation conflicts with existing file in ZBM"
	      return 0
	    fi
	    # We suppose the keylocation has value in format file:///something/key
	  fail_stamp="/tmp/clevis-autoboot-failed.${unlock_dataset//\//_}"

	        if [[ "$KEYSTATUS" == "unavailable" ]]; then
        if is_auto_phase && [[ -e "$fail_stamp" ]]; then
          zwarn "automatic clevis unlock already failed for $unlock_dataset in this boot"
          return 1
        fi
        # Prepare the key with password for unlocking in right place
        mkdir -p "$(dirname "$KEYFILE")"
	CLEVIS_LOCATION="$(kcl_get clevis.store || true)"
        CLEVIS_STORE="$(kcl_get clevis.file_location || true)"
        if [[ -z "$CLEVIS_LOCATION" ]]; then
          if zfs get -H -p -o value latchset.clevis:jwe -s local "$unlock_dataset" 2>/dev/null | grep -qv '^-'; then
            CLEVIS_LOCATION="zfs"
          elif ensure_efivarfs >/dev/null 2>&1 && has_efivar_jwe_payload_for "$unlock_dataset"; then
            CLEVIS_LOCATION="efi"
          elif [[ -n "$CLEVIS_STORE" && "$CLEVIS_STORE" != "-" ]]; then
            CLEVIS_LOCATION="vfat"
          else
            CLEVIS_LOCATION="none"
          fi
        fi
        log_hook notice "clevis JWE backend for $unlock_dataset: $CLEVIS_LOCATION"
	if [[ "$CLEVIS_LOCATION" == "zfs" ]]; then
          JWE="$(zfs get -H -p -o value latchset.clevis:jwe -s local "$unlock_dataset")"
	elif [[ "$CLEVIS_LOCATION" == "efi" ]]; then
          ensure_efivarfs || {
            zwarn "efivarfs is unavailable"
            return 1
          }
          JWE="$(read_efivar_payload_for "$unlock_dataset")"
		elif [[ "$CLEVIS_LOCATION" == "vfat" ]]; then
	          if [[ -n "$CLEVIS_STORE" && "$CLEVIS_STORE" != "-" ]]; then
	            :
	          else
	            zwarn "clevis.file_location is empty for vfat JWE store"
	            return 1
	          fi
	else
          zwarn "no clevis JWE store is configured"
          return 1
	fi
        mkdir -p "$(dirname /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key)"
	        if { [[ "$CLEVIS_LOCATION" == "efi" ]] && unlock_efi_jwe_to_file "$unlock_dataset" /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key; } || \
	           { [[ "$CLEVIS_LOCATION" == "vfat" ]] && unlock_vfat_jwe_to_file "$unlock_dataset" /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key "$CLEVIS_STORE"; } || \
	           { [[ "$CLEVIS_LOCATION" != "efi" && "$CLEVIS_LOCATION" != "vfat" ]] && clevis_decrypt_to_file "$JWE" /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key && \
	             zfs_load_key_check_file "$unlock_dataset" /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key; }; then
	          rm -f "$fail_stamp"
	          mv /tmp/"$dataset_for_clevis_unlock"_clevis_temp_key "$KEYFILE"
	          mark_keyfile_created "$KEYFILE"
	          return 0
        else
          RESEAL=""
          if ! is_manual_phase; then
            if RESEAL="$(read_reseal_key_unattended "$unlock_dataset")"; then
              rm -f "$fail_stamp"
            else
            : > "$fail_stamp"
            populate_pcr_statuses "$unlock_dataset" "$CLEVIS_LOCATION" "${CLEVIS_STORE:-}" || true
            notify_autoboot_failure "$unlock_dataset" "clevis decrypt or zfs load-key verification failed"
            zwarn "automatic clevis unlock failed for $unlock_dataset in auto-boot mode"
            return 1
            fi
          else
            # We have autodecrypt flag set to on, however dataset can't be unlocked. Offer resealing the password
	    if [[ "$CLEVIS_LOCATION" != "zfs" && "$CLEVIS_LOCATION" != "efi" ]]; then
              if [[ "$CLEVIS_STORE" == "-" ]]; then
                  # We failed. The jwe location is not correctly stored in dataset
                  zwarn "We failed. The jwe file location is not correctly defined in commandline"
                  notify_autoboot_failure "$unlock_dataset" "clevis.file_location is not defined for vfat backend"
                  return 1
              fi
	    fi

	    populate_pcr_statuses "$unlock_dataset" "$CLEVIS_LOCATION" "${CLEVIS_STORE:-}" || true

            RESEAL="$(reseal_data_set "$unlock_dataset")"
          fi
          if [[ "$RESEAL" != "" ]]; then
            # We are fine
            PCR_IDS="$(kcl_get clevis.pcr_ids || printf '1,4,5,7,9')"
            if ! seal_clevis_jwe_files "$RESEAL" "$PCR_IDS"; then
              zwarn "Failed to create clevis TPM2 JWE for dataset $unlock_dataset"
              if ! is_manual_phase; then
                : > "$fail_stamp"
              fi
              notify_autoboot_failure "$unlock_dataset" "clevis TPM2 reseal failed"
              echo "$RESEAL" >"$KEYFILE"
              return 0
            fi
	    if [[ "$CLEVIS_LOCATION" == "zfs" ]]; then
              zdebug "Try to store correct jwe in $unlock_dataset"
              pool=${unlock_dataset%/*}
              if ! with_rw_pool "$pool" store_clevis_jwe_zfs "$unlock_dataset"; then
                zwarn "Failed to store clevis JWE in ZFS property for $unlock_dataset"
                echo "$RESEAL" >"$KEYFILE"
                return 0
              fi
              jwe_check="$(zfs get -H -p -o value latchset.clevis:jwe -s local "$unlock_dataset")"
	    elif [[ "$CLEVIS_LOCATION" == "efi" ]]; then
              zdebug "Try to store correct jwe in dataset-specific and generic efivars for $unlock_dataset"
              if ! ensure_efivarfs; then
                zwarn "efivarfs is unavailable; booting with entered key without storing clevis JWE"
                echo "$RESEAL" >"$KEYFILE"
                return 0
              fi
              mount -o rw,remount /sys/firmware/efi/efivars
              efivar_write_rc=0
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs.jwe || efivar_write_rc=1
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs_1.jwe "_1" || efivar_write_rc=1
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs_4.jwe "_4" || efivar_write_rc=1
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs_5.jwe "_5" || efivar_write_rc=1
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs_7.jwe "_7" || efivar_write_rc=1
              write_efivar_payload_for "$unlock_dataset" /tmp/clevis_zfs_9.jwe "_9" || efivar_write_rc=1
              mount -o ro,remount /sys/firmware/efi/efivars
              if [[ "$efivar_write_rc" != "0" ]]; then
                zwarn "Failed to store one or more clevis JWE EFI variables for $unlock_dataset"
              fi
              jwe_check="$(read_efivar_payload_for "$unlock_dataset")"
	    else
              zdebug "Try to store correct jwe in dataset-specific Clevis.JWE file"
              if ! mount_jwe_store "$CLEVIS_STORE" rw; then
                zwarn "failed to mount clevis JWE store; booting with entered key without storing clevis JWE"
                echo "$RESEAL" >"$KEYFILE"
                return 0
              fi
              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs.jwe
              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs_1.jwe "_1"
              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs_4.jwe "_4"
	              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs_5.jwe "_5"
	              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs_7.jwe "_7"
	              write_jwe_store_dataset_file "$unlock_dataset" /tmp/clevis_zfs_9.jwe "_9"
	              write_jwe_store_generic_file /tmp/clevis_zfs.jwe
	              write_jwe_store_generic_file /tmp/clevis_zfs_1.jwe "_1"
	              write_jwe_store_generic_file /tmp/clevis_zfs_4.jwe "_4"
	              write_jwe_store_generic_file /tmp/clevis_zfs_5.jwe "_5"
	              write_jwe_store_generic_file /tmp/clevis_zfs_7.jwe "_7"
	              write_jwe_store_generic_file /tmp/clevis_zfs_9.jwe "_9"
	              jwe_check="$(read_jwe_store_dataset_file "$unlock_dataset")"
	              umount_jwe_store
		    fi
            # check if we are fine
            if clevis_decrypt_to_file "$jwe_check" /tmp/"$dataset_for_clevis_unlock"_clevis_verify_key && \
               zfs_load_key_check_file "$unlock_dataset" /tmp/"$dataset_for_clevis_unlock"_clevis_verify_key; then
              rm -f /tmp/"$dataset_for_clevis_unlock"_clevis_verify_key
              zdebug "The jwe was correctly stored in $CLEVIS_LOCATION for dataset $unlock_dataset"
            else
              rm -f /tmp/"$dataset_for_clevis_unlock"_clevis_verify_key
              # We failed. The jwe is not correctly stored in dataset
              zwarn "We failed. The jwe was not correctly stored in $CLEVIS_LOCATION for dataset $unlock_dataset"
              echo "$RESEAL" >"$KEYFILE"
              return 0
	            fi
	            echo "$RESEAL" >"$KEYFILE"
	            mark_keyfile_created "$KEYFILE"
	            return 0
          else
            # We don't want to reseal
            return 2
          fi
        fi
    else
      zwarn "This is strange. Without our help the key is available. Probably keyfile was by mistake put into ZBM initramfs. Plese recheck ZBM configuration"
      return 0
    fi
  else
    #  That's not us
    zdebug "Flag for automatic decryption latchset.clevis:decrypt is not set for dataset $dataset_for_clevis_unlock"
    return 0
  fi
}

######################
### end of clevis hook
######################

######################
### Hook entry point
######################

# Source functional libraries, logging and configuration
sources=(
  /lib/profiling-lib.sh
  /etc/zfsbootmenu.conf
  /lib/zfsbootmenu-kcl.sh
  /lib/zfsbootmenu-core.sh
  /lib/kmsg-log-lib.sh
  /etc/profile
)

for src in "${sources[@]}"; do
  # shellcheck disable=SC1090
  if ! source "${src}" >/dev/null 2>&1 ; then
    echo -e "\033[0;31mWARNING: ${src} was not sourced; unable to proceed\033[0m"
    exec /bin/bash
  fi
done

unset src sources

hook_dataset="${1:-${ZBM_ENCRYPTION_ROOT:-}}"
load_key_clevis "${hook_dataset}"
hook_rc=$?
# handover mode: the pool's keylocation is prompt, so ZFSBootMenu would ask;
# load the unlocked key from tmpfs here instead
if [ "${hook_rc}" -eq 0 ] && [ -n "${HANDOVER_KEYFILE:-}" ] && [ -s "${KEYFILE}" ] && \
   [ "$(zfs get -H -p -o value keystatus "${unlock_dataset}" 2>/dev/null)" = "unavailable" ]; then
  chmod 0600 "${KEYFILE}"
  zfs load-key -L "file://${KEYFILE}" "${unlock_dataset}" 2>>"${CLEVIS_HOOK_LOG}" || hook_rc=1
fi
exit "${hook_rc}"
