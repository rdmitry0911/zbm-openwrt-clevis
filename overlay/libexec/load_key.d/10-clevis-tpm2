#!/bin/bash
# load_key hook: unlocks the encryption root of the boot environment.
#
# Automatic phase: the key comes from a JWE (clevis format) that the TPM opens
# only in the state the operator trusted last. Anything else is a refusal with
# the reason; no prompts.
# Manual phase (after a login): the same attempt, then one screen that says what
# changed and takes the passphrase; by default that also trusts this state.
#
# Expects: keylocation=file:///... (the key file is embedded in the target's
# initramfs, inside the encrypted pool) or osxpve.handover. Settings: kcl.env
# written by zbm-kcl-apply.
#
# arg1: encryption root; returns 0 unlocked (key file in place), 1 failed,
# 2 not ours / declined.

for _f in /etc/zfsbootmenu-kcl.env /run/zbm-runtime/kcl.env; do
  # shellcheck disable=SC1090
  [ -r "${_f}" ] && source "${_f}"
done

CLEVIS_HOOK_LOG=/tmp/load-key-clevis-hook.log
CLEVIS_EFIVAR_GUID="55555555-5555-5555-5555-555555555555"
WORK=/run/zbm-clevis
source /lib/zbm-ui.sh
source /lib/zbm-tpm.sh
source /lib/zbm-notify.sh
umask 077
mkdir -p "${WORK}"

clevis_decrypt_to_file()
{
  local payload="$1"
  local outfile="$2"

  printf '%s' "${payload}" | clevis decrypt > "${outfile}" 2>>"${CLEVIS_HOOK_LOG}"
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

  printf '%s' "${path}" >"$(keyfile_marker "${path}")" 2>/dev/null || true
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

get_fs_value()
{
        fs="$1"
        value=$2

        zfs get -H -ovalue "$value" "$fs" 2> /dev/null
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
    # the state next to a seal; _1 ... _9: per-PCR probes of older images
    *_state|*_1|*_4|*_5|*_7|*_9)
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

# --- seal and state in the chosen store ---

# prints the store for this dataset: clevis.store, else where a seal exists
seal_store()
{
  local dataset="$1" store

  store="$(kcl_get clevis.store || true)"
  if [ -z "${store}" ]; then
    if [ "$(zfs get -H -p -o value latchset.clevis:jwe -s local "${dataset}" 2>/dev/null || echo -)" != "-" ]; then
      store=zfs
    elif ensure_efivarfs >/dev/null 2>&1 && has_efivar_jwe_payload_for "${dataset}"; then
      store=efi
    elif [ -n "$(kcl_get clevis.file_location || true)" ]; then
      store=vfat
    else
      store=zfs
    fi
  fi
  printf '%s' "${store}"
}

# read_seal DATASET STORE SUFFIX: the JWE ("") or its state ("_state")
read_seal()
{
  local dataset="$1" store="$2" suffix="$3" value

  case "${store}" in
    zfs)
      if [ "${suffix}" = _state ]; then
        zfs get -H -p -o value latchset.clevis:state -s local "${dataset}" 2>/dev/null | jose b64 dec -i- -O- 2>/dev/null
      else
        value="$(zfs get -H -p -o value latchset.clevis:jwe -s local "${dataset}" 2>/dev/null || true)"
        [ "${value}" = "-" ] || printf '%s' "${value}"
      fi
      ;;
    efi)
      ensure_efivarfs && read_efivar_payload_for "${dataset}" "${suffix}"
      ;;
    vfat)
      mount_jwe_store "$(kcl_get clevis.file_location || true)" ro || return 1
      read_jwe_store_dataset_file "${dataset}" "${suffix}" 2>/dev/null
      umount_jwe_store
      ;;
  esac
}

write_seal_zfs()
{
  local dataset="$1" n

  zfs set latchset.clevis:jwe="$(cat "${WORK}/jwe")" "${dataset}" || return 1
  zfs set latchset.clevis:state="$(jose b64 enc -I "${WORK}/state")" "${dataset}" || return 1
  for n in 1 4 5 7 9; do zfs inherit "latchset.clevis:jwe_${n}" "${dataset}" 2>/dev/null; done
  return 0
}

write_seal_efi()
{
  local dataset="$1" rc=0 n f

  ensure_efivarfs || return 1
  mount -o rw,remount /sys/firmware/efi/efivars || return 1
  # the per-PCR probes of older images only take NVRAM
  for n in 1 4 5 7 9; do
    for f in "ClevisJWE_$(clevis_store_tag "${dataset}")_${n}" "ClevisJWE_${n}"; do
      f="/sys/firmware/efi/efivars/${f}-${CLEVIS_EFIVAR_GUID}"
      [ -e "${f}" ] && { chattr -i "${f}"; rm -f "${f}"; } 2>/dev/null
    done
  done
  write_efivar_payload_for "${dataset}" "${WORK}/jwe" || rc=1
  write_efivar_payload_for "${dataset}" "${WORK}/state" "_state" || rc=1
  mount -o ro,remount /sys/firmware/efi/efivars
  return "${rc}"
}

write_seal_vfat()
{
  local dataset="$1" rc=0 n

  mount_jwe_store "$(kcl_get clevis.file_location || true)" rw || return 1
  write_jwe_store_dataset_file "${dataset}" "${WORK}/jwe" || rc=1
  write_jwe_store_dataset_file "${dataset}" "${WORK}/state" "_state" || rc=1
  write_jwe_store_generic_file "${WORK}/jwe" || rc=1
  write_jwe_store_generic_file "${WORK}/state" "_state" || rc=1
  for n in 1 4 5 7 9; do
    rm -f "$(jwe_store_path)/$(jwe_store_filename "${dataset}" "_${n}")" "$(jwe_store_path)/Clevis.JWE_${n}"
  done
  umount_jwe_store
  return "${rc}"
}

# unseal DATASET STORE OUTFILE: a stored seal opens and its key fits the dataset
unseal()
{
  local dataset="$1" store="$2" out="$3" jwe

  case "${store}" in
    efi) ensure_efivarfs && unlock_efi_jwe_to_file "${dataset}" "${out}" ;;
    vfat) unlock_vfat_jwe_to_file "${dataset}" "${out}" "$(kcl_get clevis.file_location || true)" ;;
    *)
      jwe="$(read_seal "${dataset}" zfs "")"
      [ -n "${jwe}" ] && clevis_decrypt_to_file "${jwe}" "${out}" && zfs_load_key_check_file "${dataset}" "${out}"
      ;;
  esac
}

# trust DATASET STORE PASSPHRASE: seal the key to this boot, store it, read it back
trust()
{
  local dataset="$1" store="$2" pass="$3" rc=1

  if printf '%s' "${pass}" | zbm_seal >"${WORK}/jwe" 2>>"${CLEVIS_HOOK_LOG}" && [ -s "${WORK}/jwe" ]; then
    zbm_state_now >"${WORK}/state"
    case "${store}" in
      zfs) with_rw_pool "${dataset%%/*}" write_seal_zfs "${dataset}" ;;
      efi) write_seal_efi "${dataset}" ;;
      vfat) write_seal_vfat "${dataset}" ;;
      *) false ;;
    esac >>"${CLEVIS_HOOK_LOG}" 2>&1 && unseal "${dataset}" "${store}" "${WORK}/verify" && rc=0
  fi
  zbm_wipe "${WORK}/verify"
  rm -f "${WORK}/jwe" "${WORK}/state"
  return "${rc}"
}

# --- the hook ---

put_key()
{
  mkdir -p "$(dirname "${KEYFILE}")"
  printf '%s\n' "$1" >"${KEYFILE}"
  mark_keyfile_created "${KEYFILE}"
}

check_pass() { zfs_load_key_check_prompt "${unlock_dataset}" "$1"; }

load_key_clevis()
{
  local dataset="$1" store pass="" can_trust=1 why handover=""
  local -a lines

  unlock_dataset="$(dataset_encryption_root "${dataset}" || printf '%s' "${dataset}")"
  init_hook_log
  exec 2>>"${CLEVIS_HOOK_LOG}"   # the screen is for the operator
  unlock_dataset_clevis_allowed "${unlock_dataset}" || return 2

  KEYLOCATION="$(get_fs_value "${unlock_dataset}" keylocation)"
  KEYFILE="${KEYLOCATION#file://}"
  # osx-over-proxmox handover (osxpve.handover=efi|kexec): the pool keeps
  # keylocation=prompt (its system also boots directly); the key goes to tmpfs,
  # is loaded below, and osxpve-handover or osxpve-kexec-initrd passes it on
  case "$(kcl_get osxpve.handover || true)" in efi|kexec) handover=1 ;; esac
  if [ "${KEYLOCATION}" = "prompt" ] && [ -n "${handover}" ]; then
    KEYFILE=/run/osxpve-handover/key
    KEYLOCATION="file://${KEYFILE}"
    HANDOVER_KEYFILE=1
  fi

  [ "$(get_fs_value "${unlock_dataset}" keystatus)" = "unavailable" ] || return 0
  if [ "${KEYLOCATION}" = "${KEYFILE}" ] || [ -z "${KEYFILE}" ]; then
    # keylocation=prompt: ZFSBootMenu asks by itself, a refusal needs a reason
    is_manual_phase || zbm_refused "${unlock_dataset}" "keylocation is not file:///..., see docs/build-and-install.md"
    is_manual_phase && return 0
    return 1
  fi
  if [ -f "${KEYFILE}" ]; then
    keyfile_created_by_hook "${KEYFILE}" && zfs_load_key_check_file "${unlock_dataset}" "${KEYFILE}" && return 0
    if ! keyfile_created_by_hook "${KEYFILE}"; then
      is_manual_phase || zbm_refused "${unlock_dataset}" "the image already has a file ${KEYFILE}"
      return 1
    fi
  fi

  store="$(seal_store "${unlock_dataset}")"
  log_hook notice "store for ${unlock_dataset}: ${store}"

  if [ "$(kcl_get clevis.decrypt || true)" != yes ]; then
    can_trust=0; lines=("Automatic unlock is off (clevis.decrypt=no).")
  elif ! zbm_have_tpm; then
    can_trust=0; lines=("No TPM here: the passphrase is needed at every start.")
  elif ! zbm_options_measured; then
    can_trust=0; lines=("This firmware does not measure the boot options: an automatic unlock would not be safe.")
  elif unseal "${unlock_dataset}" "${store}" "${WORK}/key"; then
    mkdir -p "$(dirname "${KEYFILE}")"
    mv "${WORK}/key" "${KEYFILE}"
    mark_keyfile_created "${KEYFILE}"
    return 0
  else
    zbm_wipe "${WORK}/key"
    read_seal "${unlock_dataset}" "${store}" "_state" >"${WORK}/old"
    zbm_why "${WORK}/old" "$([ -n "$(read_seal "${unlock_dataset}" "${store}" "")" ] && echo 1)"
    lines=("${ZBM_WHY[@]}")
    rm -f "${WORK}/old"
  fi

  if is_manual_phase; then
    if ! ui_unlock "${unlock_dataset}" "${can_trust}" check_pass "${lines[@]}"; then
      [ "${UI_ACTION}" != other ] || : >/run/zbm-want-other
      return 2
    fi
    pass="${UI_PASS}"
    : >/run/zbm-asked
    [ "${UI_ACTION}" = menu ] && : >/run/zbm-want-menu
    [ "${UI_ACTION}" = trust ] || can_trust=0
  else
    # first start after an installation: the installer left the passphrase
    pass="$(read_reseal_key_unattended "${unlock_dataset}")"
    if [ -z "${pass}" ]; then
      zbm_refused "${unlock_dataset}" "${lines[@]}"
      return 1
    fi
  fi

  if [ "${can_trust}" = 1 ]; then : >/run/zbm-trusted; else rm -f /run/zbm-trusted; fi
  if [ "${can_trust}" = 1 ] && ! trust "${unlock_dataset}" "${store}" "${pass}"; then
    log_hook warn "seal for ${unlock_dataset} not stored (${store})"
    ! is_manual_phase || { ui_print " $(ui_warn "The seal could not be stored (${store}): the next start will ask again.")"; sleep 3; }
  fi
  put_key "${pass}"
  return 0
}

for src in /lib/profiling-lib.sh /etc/zfsbootmenu.conf /lib/zfsbootmenu-kcl.sh \
  /lib/zfsbootmenu-core.sh /lib/kmsg-log-lib.sh; do
  # shellcheck disable=SC1090
  source "${src}" >/dev/null 2>&1 || { log_hook err "${src} was not sourced"; exit 1; }
done
unset src

load_key_clevis "${1:-${ZBM_ENCRYPTION_ROOT:-}}"
hook_rc=$?
# handover mode: the pool's keylocation is prompt, so ZFSBootMenu would ask;
# load the unlocked key from tmpfs here instead
if [ "${hook_rc}" -eq 0 ] && [ -n "${HANDOVER_KEYFILE:-}" ] && [ -s "${KEYFILE}" ] && \
   [ "$(zfs get -H -p -o value keystatus "${unlock_dataset}" 2>/dev/null)" = "unavailable" ]; then
  zfs load-key -L "file://${KEYFILE}" "${unlock_dataset}" 2>>"${CLEVIS_HOOK_LOG}" || hook_rc=1
fi
# kexec_kernel starts nothing that lies outside an encryption root opened here
[ "${hook_rc}" -ne 0 ] || printf '%s\n' "${unlock_dataset}" >>/run/zbm-unlocked
exit "${hook_rc}"
