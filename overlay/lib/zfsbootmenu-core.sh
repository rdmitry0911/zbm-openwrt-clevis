#!/bin/bash
# vim: softtabstop=2 shiftwidth=2 expandtab

# Include guard
[ -n "${_ZFSBOOTMENU_CORE}" ] && return
readonly _ZFSBOOTMENU_CORE=1

# shellcheck disable=1091
if ! source /lib/zfsbootmenu-kcl.sh >/dev/null 2>&1; then
  zerror "failed to load KCL manipulation functions"
  exit 1
fi

for _zbm_runtime_env in /etc/zfsbootmenu-kcl.env /run/zbm-runtime/kcl.env; do
  [ -r "${_zbm_runtime_env}" ] && source "${_zbm_runtime_env}" >/dev/null 2>&1
done
unset _zbm_runtime_env
source /lib/zbm-ui.sh
source /lib/zbm-tpm.sh
source /lib/zbm-disks.sh

# arg1: text with color sequences
# prints: text with color sequences removed
# returns: nothing

decolorize() {
  shopt -s extglob
  echo "${1//+(\\033\[[0-1];3[0-7]m|\\033\[0m|[[:cntrl:]]\[[0-1];3[0-7]m|[[:cntrl:]]\[0m)/}"
  shopt -u extglob
}

# arg1: color name
# arg2...argN: text to color
# prints: text with color escape codes
# returns: nothing

colorize() {
  local color
  color="${1}"
  shift
  case "${color}" in
    black)        echo -e -n '\033[0;30m' ;;
    red)          echo -e -n '\033[0;31m' ;;
    green)        echo -e -n '\033[0;32m' ;;
    orange)       echo -e -n '\033[0;33m' ;;
    blue)         echo -e -n '\033[0;34m' ;;
    magenta)      echo -e -n '\033[0;35m' ;;
    cyan)         echo -e -n '\033[0;36m' ;;
    lightgray)    echo -e -n '\033[0;37m' ;;
    darkgray)     echo -e -n '\033[1;30m' ;;
    lightred)     echo -e -n '\033[1;31m' ;;
    lightgreen)   echo -e -n '\033[1;32m' ;;
    yellow)       echo -e -n '\033[1;33m' ;;
    lightblue)    echo -e -n '\033[1;34m' ;;
    lightmagenta) echo -e -n '\033[1;35m' ;;
    lightcyan)    echo -e -n '\033[1;36m' ;;
    white)        echo -e -n '\033[1;37m' ;;
    *)            echo -e -n '\033[0m' ;;
  esac
  echo -e -n "$@"
  echo -e -n '\033[0m'
}

# arg1: text to center
# prints: left-padded text
# returns: nothing

center_string() {
  printf "%*s" $(( ( ${#1} + COLUMNS ) / 2 )) "${1}"
}

# arg1: hostid, as hex number without leading "0x"
# prints: nothing
# returns: 0 on successful write, 1 on error

write_hostid() {
  local hostid ret splmod
  splmod="/sys/module/spl/parameters/spl_hostid"

  # Normalize the hostid
  if ! hostid="$( printf "%08x" "0x${1:-0}" 2>/dev/null )"; then
    zerror "invalid hostid $1"
    return 1
  fi


  if echo -ne "\\x${hostid:6:2}\\x${hostid:4:2}\\x${hostid:2:2}\\x${hostid:0:2}" > "/etc/hostid" ; then
    zdebug "wrote hostid ${hostid} to /etc/hostid"
    if [ -w "${splmod}" ]; then
      echo 0 > "${splmod}" || zwarn "failed to force spl.spl_hostid=0 for host ID matching"
    fi
  else
    zerror "unable to write $hostid to /etc/hostid"
    return 1
  fi

  return 0
}

# args: no arguments
# prints: hostid used by the SPL kmod, as hex with 0x prefix
# returns: 0 on successful read, 1 on failure

get_spl_hostid() {
  local spl_hostid

  # Prefer the module parameter if it exists and is nonzero
  if [ -r /sys/module/spl/parameters/spl_hostid ]; then
    read -r spl_hostid < /sys/module/spl/parameters/spl_hostid
    if [ "${spl_hostid}" -ne 0 ]; then
      # Value is decimal, convert to hex for consistency
      zdebug "hostid from spl.spl_hostid: ${spl_hostid}"
      printf "0x%08x" "${spl_hostid}"
      return 0
    fi
  fi

  # Otherwise look to /etc/hostid, if possible
  if [ -r /etc/hostid ] && command -v od >/dev/null 2>&1; then
    spl_hostid="$( od -tx4 -N4 -An /etc/hostid 2>/dev/null )"
    spl_hostid="${spl_hostid//[[:space:]]/}"
    if [ -n "${spl_hostid}" ]; then
      zdebug "hostid from /etc/hostid: ${spl_hostid}"
      echo -n "0x${spl_hostid}"
      return 0
    fi
  fi

  # Finally, fall back to ${BASE}/spl_hostid if a host match was performed
  if [ -r "${BASE}/spl_hostid" ]; then
    read -r spl_hostid < "${BASE}/spl_hostid"
    if [ -n "${spl_hostid}" ]; then
      zdebug "hostid from ${BASE}/spl_hostid: ${spl_hostid}"
      echo -n "0x${spl_hostid}"
      return 0
    fi
  fi

  return 1
}


# arg1: optional specific pool to inspect
# prints: <imported pool>;<hostid>
# returns: 0 on successful pool import, 1 on failure

match_hostid() {
  local importable pool state hostid hostid_re single
  importable=()

  single="${1}"
  hostid_re='hostid=([A-Fa-f0-9]{1,8})'

  if [ -n "${single}" ]; then
    importable+=( "${single}" )
  else
    while read -r line; do
      case "$line" in
        pool*)
          pool="${line#pool: }"
          ;;
        state*)
          state="${line#state: }"
          # shellcheck disable=SC2154
          if [ "${state}" == "ONLINE" ] && [ -n "${pool}" ] && [ "${pool}" != "${root}" ]; then
            importable+=("${pool}")
            pool=""
          fi
          ;;
      esac
    done <<<"$( zpool import )"
  fi

  zdebug "importable pools: ${importable[*]}"

  for pool in "${importable[@]}"; do
    zdebug "trying to import: ${pool}"

    if [[ $( zpool import -o readonly=on -N "${pool}" 2>&1 ) =~ $hostid_re ]] ; then
      hostid="$( printf "%08x" "0x${BASH_REMATCH[1]}" )"
      zdebug "discovered pool owner hostid: ${hostid}"
    else
      zdebug "unable to scrape hostid for ${pool}, skipping"
      continue
    fi

    if ! write_hostid "${hostid}"; then
      zdebug "failed to set hostid ${hostid}, skipping import of pool ${pool}"
      continue
    fi

    if read_write='' import_pool "${pool}"; then
      zdebug "successfully imported ${pool}"

      zwarn "imported ${pool} with assumed hostid ${hostid}"
      zwarn "set spl_hostid=${hostid} on ZBM KCL or regenerate with corrected /etc/hostid"

      echo "${pool};${hostid}"
      return 0
    fi
  done

  # no pools could be imported, we failed to match a hostid
  return 1
}

# args: none
# prints: nothing
# returns: 0 if at least one pool is available

check_for_pools() {
  local pool

  while read -r pool ; do
    [ -n "${pool}" ] && return 0
  done <<<"$( zpool list -H -o name )"

  return 1
}

# arg1: ZFS filesystem name
# prints: mountpoint
# returns: 0 on success
#
# If the filesystem is locked, this method fails without attempting unlock

mount_zfs() {
  local fs rwo mnt ret pool

  fs="${1}"

  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi

  if be_is_locked "${fs}" >/dev/null; then
    zerror "${fs} is locked, unable to mount filesystem"
    zdebug "${fs} is locked, returning"
    return 1
  fi

  mnt="$( be_location "${fs}" )/mnt"
  mkdir -p "${mnt}"

  if awk -v zfsfs="${fs}" -v mp="${mnt}" \
    '$1 == zfsfs && $2 == mp { found=1 } END { exit !found }' \
    /proc/mounts 2>/dev/null
  then
    zdebug "${fs} already mounted at ${mnt}"
    echo "${mnt}"
    return 0
  fi

  # filesystems are readonly by default, but read-write mounts may be requested
  rwo="ro"

  # shellcheck disable=SC2154
  if [ -n "${allow_rw}" ]; then
    pool="${fs%%/*}"
    if is_snapshot "${fs}" ; then
      zwarn "read-write mount of ${fs} forbidden, filesystem is a snapshot"
    elif is_writable "${pool}" ; then
      rwo="rw"
      zdebug "allowing requested read-write mount of ${fs}"
    else
      zwarn "read-write mount of ${fs} forbidden, pool ${pool} is not writable"
    fi
  fi

  # zfsutil is required for non-legacy mounts and omitted for legacy mounts or snapshots
  if [ "$(zfs get -H -o value mountpoint "${fs}")" = "legacy" ] || is_snapshot "${fs}" ; then
    zdebug "mounting ${fs} at ${mnt} (${rwo})"
    mount -o "${rwo}" -t zfs "${fs}" "${mnt}"
    ret=$?
  else
    zdebug "mounting ${fs} at ${mnt} (${rwo}) with zfsutil"
    zdebug "mount -o zfsutil,${rwo} -t zfs ${fs} ${mnt}"
    mount -o "zfsutil,${rwo}" -t zfs "${fs}" "${mnt}"
    ret=$?
  fi

  echo "${mnt}"
  zdebug "mount return code: ${ret}"
  return ${ret}
}

# arg1: mounted boot environment root
# arg2: root filesystem of the boot environment
# prints: nothing
# returns: 0 if a separate /boot dataset was mounted, 1 otherwise

# arg1: ZFS filesystem of a boot environment
# prints: its separate /boot: <BE>/boot or .../<name of the BE>. Only under the
# encryption root of the BE: a kernel from outside is not its kernel, and must not
# hide the right one either

be_boot_dataset() {
  zfs list -H -o name,mountpoint,encryptionroot 2>/dev/null | awk -F'\t' -v fs="${1}" -v leaf="/${1##*/}" \
    -v root="$( zfs get -H -o value encryptionroot "${1}" )" '
    $2 == "/boot" && $3 == root && ($1 == fs "/boot" || substr($1, length($1) - length(leaf) + 1) == leaf) { print $1; exit }'
}

mount_be_boot() {
  local mnt fs bootfs ret

  mnt="${1}"
  fs="${2}"

  if [ -z "${mnt}" ] || [ -z "${fs}" ]; then
    zerror "mountpoint or filesystem is undefined"
    return 1
  fi

  [ -d "${mnt}/boot" ] || mkdir -p "${mnt}/boot"

  bootfs="$( be_boot_dataset "${fs%@*}" )"
  if [ -n "${bootfs}" ] && is_snapshot "${fs}"; then
    # the /boot of that moment, or none
    zfs list "${bootfs}@${fs#*@}" >/dev/null 2>&1 || return 1
    bootfs="${bootfs}@${fs#*@}"
  fi

  if [ -z "${bootfs}" ] || [ "${bootfs}" = "${fs}" ]; then
    zdebug "no separate /boot dataset found for ${fs}"
    return 1
  fi

  if awk -v zfsfs="${bootfs}" -v mp="${mnt}/boot" \
    '$1 == zfsfs && $2 == mp { found=1 } END { exit !found }' \
    /proc/mounts 2>/dev/null
  then
    zdebug "${bootfs} already mounted at ${mnt}/boot"
    return 0
  fi

  zdebug "mounting separate boot dataset ${bootfs} at ${mnt}/boot"
  if [ "$(zfs get -H -o value mountpoint "${bootfs}")" = "legacy" ] || is_snapshot "${bootfs}" ; then
    mount -o ro -t zfs "${bootfs}" "${mnt}/boot"
    ret=$?
  else
    mount -o zfsutil,ro -t zfs "${bootfs}" "${mnt}/boot"
    ret=$?
  fi

  if [ "${ret}" -ne 0 ]; then
    zwarn "failed to mount separate /boot dataset ${bootfs} for ${fs}"
    return 1
  fi

  return 0
}

# arg1: mounted boot environment root
# prints: nothing
# returns: 0 on successful cleanup, 1 otherwise

umount_be() {
  local mnt ret

  mnt="${1}"
  ret=0

  if [ -z "${mnt}" ]; then
    zerror "mountpoint is undefined"
    return 1
  fi

  if awk -v mp="${mnt}/boot" '$2 == mp { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
    umount "${mnt}/boot" || ret=1
  fi

  if awk -v mp="${mnt}" '$2 == mp { found=1 } END { exit !found }' /proc/mounts 2>/dev/null; then
    umount "${mnt}" || ret=1
  fi

  return "${ret}"
}

# arg1: zfs dataset name
# returns: 0 if filesystem

is_zfs_filesystem() {
  local dataset

  dataset="${1}"

  if [ -z "${dataset}" ]; then
    zerror "dataset undefined"
    return 1
  fi

  zfs list -H -o name -t filesystem "${dataset}" >/dev/null 2>&1 && return 0

  return 1
}

# arg1: bootfs kernel initramfs
# prints: nothing
# returns: 1 on error, otherwise does not return

kexec_kernel() {
  local selected fs kernel initramfs tdhook output

  selected="${1}"
  if [ -z "${selected}" ]; then
    zerror "fs, kernel, initramfs undefined"
    return 130
  fi

  # zfs filesystem
  # kernel
  # initramfs
  IFS=' ' read -r fs kernel initramfs <<<"${selected}"

  zdebug "fs: ${fs}, kernel: ${kernel}, initramfs: ${initramfs}"

  CLEAR_SCREEN=1 load_key "${fs}"

  # Only what the encryption opened in this boot covers may run: a dataset next
  # to it can be anyone's. By hand, an unencrypted system still starts, after a
  # question.
  local encroot
  encroot="$( be_has_encroot "${fs}" )"
  if [ -z "${encroot}" ] || ! grep -qsxF "${encroot}" /run/zbm-unlocked; then
    if [ "${ZBM_AUTO_BOOT:-0}" = 1 ]; then
      if ! auto_plain; then
        zerror "${fs} is not on an encryption root unlocked in this boot, not started"
        ( source /lib/zbm-notify.sh; zbm_refused "${fs}" "It is not protected by the unlocked encryption: it may have been replaced." \
          "$( [ -n "${encroot}" ] || echo "Unencrypted systems start by hand, or with clevis.decrypt=no." )" )
        return 1
      fi
    elif [ -z "${encroot}" ] && [ "${ZBM_PLAIN_OK:-}" != "${fs}" ]; then
      ui_clear
      ui_print " $( ui_warn "${fs} is not encrypted" ): anyone with the disk could have changed it."
      ui_print ""
      UI_NOTE="" _ui_list "" "n Do not start" "y Start anyway"
      [ "${UI_ROW}" = y ] || return 1
    fi
  fi

  tput cnorm
  tput clear

  if ! mnt=$( mount_zfs "${fs}" ); then
    emergency_shell "unable to mount $( colorize cyan "${fs}" )"
    return 1
  fi

  mount_be_boot "${mnt}" "${fs}" >/dev/null 2>&1 || true

  cli_args="$( load_be_cmdline "${fs}" )"
  root_prefix="$( find_root_prefix "${fs}" "${mnt}" )"

  # osx-over-proxmox: where kexec cannot start the next kernel (Snapdragon X2
  # laptops reset at kexec), hand over through the firmware instead: seal the
  # key for the boot environment's UKI and reboot into it (osxpve-handover)
  local handover=""
  if grep -qw 'osxpve.handover=efi' /proc/cmdline && [ -x /libexec/osxpve-handover ]; then
    handover=1
    if ! output="$( /libexec/osxpve-handover "${mnt}" "${fs}" 2>&1 )"; then
      zerror "firmware handover to ${fs} failed"
      zerror "${output}"
      umount_be "${mnt}"
      timed_prompt -d 10 \
        -m "$( colorize red 'Firmware handover failed' )" \
        -m "$( colorize orange "${output##*FAILED: }" )"
      return 1
    fi
    zinfo "${output}"
  fi

  # osx-over-proxmox kexec handover (osxpve.handover=kexec): the system's
  # initramfs gets the unlocked key as one more cpio archive, in memory only
  local kexec_initrd="${mnt}${initramfs}"
  if [ -z "${handover}" ] && grep -qw 'osxpve.handover=kexec' /proc/cmdline \
    && [ -x /libexec/osxpve-kexec-initrd ]; then
    if ! kexec_initrd="$( /libexec/osxpve-kexec-initrd "${mnt}${initramfs}" 2>&1 )"; then
      zerror "kexec handover to ${fs} failed"
      zerror "${kexec_initrd}"
      umount_be "${mnt}"
      timed_prompt -d 10 \
        -m "$( colorize red 'Kexec handover failed' )" \
        -m "$( colorize orange "${kexec_initrd##*FAILED: }" )"
      return 1
    fi
    zinfo "handing the key to ${fs} in its initramfs"
  fi

  # --reuse-video-type exists only in x86 kexec-tools (arm64's prints its
  # usage and fails the load)
  local video_arg=""
  [ "$( uname -m )" = x86_64 ] && video_arg="--reuse-video-type"

  if [ -n "${handover}" ]; then
    :
  elif ! output="$( kexec -a ${video_arg} -l "${mnt}${kernel}" \
    --initrd="${kexec_initrd}" \
    --command-line="${root_prefix}${fs} ${cli_args}" 2>&1 )"
  then
    zerror "unable to load ${mnt}${kernel} and ${mnt}${initramfs} into memory"
    zerror "${output}"
    umount_be "${mnt}"
    timed_prompt -d 10 \
      -m "$( colorize red 'Unable to load kernel or initramfs into memory' )" \
      -m "$( colorize orange "${mnt}${kernel}" )" \
      -m "$( colorize orange "${mnt}${initramfs}" )"

    return 1
  else
    if zdebug ; then
      zdebug "loaded ${mnt}${kernel} and ${mnt}${initramfs} into memory"
      zdebug "kernel command line: '${root_prefix}${fs} ${cli_args}'"
      zdebug "${output}"
    fi
  fi

  umount_be "${mnt}"
  # loaded into the kernel's kexec segments: the copy with the key goes
  [ "${kexec_initrd}" = "${mnt}${initramfs}" ] || rm -f "${kexec_initrd}"

  while read -r _pool; do
    if is_writable "${_pool}"; then
      zdebug "${_pool} is read/write, exporting"
      export_pool "${_pool}"
    fi
  done <<<"$( zpool list -H -o name )"

  # Run teardown hooks, if they exist
  if [ -d /libexec/teardown.d ]; then
    for tdhook in /libexec/teardown.d/*; do
      [ -x "${tdhook}" ] || continue
      zinfo "Processing hook: ${tdhook}"
      env "ZBM_SELECTED_INITRAMFS=${initramfs}" \
        "ZBM_SELECTED_KERNEL=${kernel}" "ZBM_SELECTED_BE=${fs}" "${tdhook}"
    done
    unset tdhook
  fi

  # no way back to the key: neither through the TPM nor in a file here
  zbm_seal_close || zwarn "could not close the TPM seal"
  for tdhook in /tmp/clevis-keyfile-created.*; do
    [ -s "${tdhook}" ] && zbm_wipe "$( cat "${tdhook}" )"
  done

  if [ -n "${handover}" ]; then
    zinfo "rebooting into ${fs} through the firmware"
    sync
    reboot -f
    return 1
  fi

  if ! output="$( kexec -e -i 2>&1 )"; then
    zerror "kexec -e -i failed!"
    zerror "${output}"
    timed_prompt -d 10 \
      -m "$( colorize red "kexec run of ${kernel} failed!" )"
    return 1
  fi
}

# arg1: snapshot name
# arg2: new BE name
# prints: nothing
# returns: 0 on success

duplicate_snapshot() {
  local selected target target_parent pool recv_args
  local fs encroot keylocation

  selected="${1}"
  if [ -z "$selected" ]; then
    zerror "selected is undefined"
    return 1
  fi
  zdebug "selected: ${selected}"

  target="${2}"
  if [ -z "$target" ]; then
    zerror "target is undefined"
    return 1
  fi
  zdebug "target: ${target}"

  pool="${selected%%/*}"
  if ! set_rw_pool "${pool}" ; then
    zerror "unable to set pool ${pool} read/write"
    return 1
  fi

  # Make sure both the source and the parent of the target are unlocked
  # NOTE: load_key should work as expected without stripping snapshot from name
  CLEAR_SCREEN=0 load_key "${selected}"

  # It is possible that the target is a top-level filesystem
  # If it is not, the parent might be locked, so make sure to unlock
  target_parent="${target%/*}"
  if [ -n "${target_parent}" ]; then
    CLEAR_SCREEN=0 load_key "${target_parent}"
  fi

  recv_args=( "-u" "-o" "canmount=noauto" "-o" "mountpoint=/" )

  if encroot="$( be_has_encroot "${selected}" )"; then
    keylocation="$( zfs get -H -o value keylocation "${encroot}" 2>/dev/null )"
    if [ -n "${keylocation}" ] && [ "${keylocation}" != "-" ]; then
      recv_args+=( "-o" "keylocation=${keylocation}" )
    fi
  fi

  recv_args+=( "${target}" )

  echo ""

  (
    trap 'exit 0' SIGINT
    if command -v mbuffer >/dev/null 2>&1; then
      # Buffer the exchange when possible
      zfs send -p -w "${selected}" | mbuffer | zfs recv "${recv_args[@]}"
    else
      zfs send -p -w "${selected}" | zfs recv "${recv_args[@]}"
    fi
  ) || return

  echo ""

  # If the source was encrypted, the raw send will have created a new
  # encryption root at the target. Move the encryption root to the parent if
  # the source was not its own encryption root.

  fs="${selected%@*}"
  if [ -z "${encroot}" ] || [ "${encroot}" = "${fs}" ]; then
    return 0
  fi

  if encroot="$( be_has_encroot "${target}" )"; then
    if [ "${encroot}" = "${target}" ]; then
      # Key must be loaded before changing
      CLEAR_SCREEN=0 load_key "${target}"
      zfs change-key -i "${target}"
    fi
  fi
}

# arg1: snapshot name
# arg2: new BE name
# arg3: prevents promotion if equal to "nopromote"; otherwise ignored
# prints: nothing
# returns: 0 on success

clone_snapshot() {
  local selected target pool opts parent

  selected="${1}"
  if [ -z "$selected" ]; then
    zerror "selected is undefined"
    return 1
  fi
  zdebug "selected: ${selected}"

  target="${2}"
  if [ -z "$target" ]; then
    zerror "target is undefined"
    return 1
  fi
  zdebug "target: ${target}"

  pool="${selected%%/*}"
  if ! set_rw_pool "${pool}" ; then
    zerror "unable to set pool ${pool} read/write"
    return 1
  fi

  parent="${selected%%@*}"
  load_key "${parent}"

  while read -r PROPERTY VALUE
  do
    case "${PROPERTY}" in
      "mountpoint")
        # explicitly set in the clone
        ;;
      "canmount")
        # explicitly set in the clone
        ;;
      *)
        zdebug "setting ${PROPERTY}=${VALUE}"
        opts+=("-o" "${PROPERTY}=${VALUE}")
        ;;
    esac
  done <<< "$( zfs get -o property,value -s local,received -H all "${parent}" )"

  # Clone must succeed to continue
  if ! zfs clone -o mountpoint=/ -o canmount=noauto "${opts[@]}" "${selected}" "${target}" ; then
    zerror "clone failed with $?"
    return 1
  fi

  if [ -n "${PROMOTE}" ]; then
    # Promotion must succeed to continue
    zdebug "promoting ${target}"
    if ! zfs promote "${target}"; then
      zerror "unable to promote ${target}"
      return 1
    fi
  fi

  return 0
}

# arg1: filesystem name
# arg2: snapshot name
# prints: nothing
# returns: 0 on success

create_snapshot() {
  local selected target pool

  selected="${1}"
  if [ -z "$selected" ]; then
    zerror "selected is undefined"
    return 1
  fi
  zdebug "selected: ${selected}"

  target="${2}"
  if [ -z "$target" ]; then
    zerror "target is undefined"
    return 1
  fi
  zdebug "target: ${target}"

  pool="${selected%%/*}"
  if ! set_rw_pool "${pool}" ; then
    zerror "unable to set pool ${pool} read/write"
    return 1
  fi

  load_key "${selected}"

  zdebug "creating snapshot ${selected}@${target}"
  if ! output="$( zfs snapshot "${selected}@${target}" )" ; then
    zdebug "unable to create snapshot: ${output}"
    return 1
  fi

  return 0
}

# arg1: snapshot name
# prints: nothing
# returns: 0 on success

rollback_snapshot() {
  local snap pool

  snap="${1}"
  pool="${snap%%/*}"
  if [ "${pool}" = "${snap}" ]; then
    zerror "unable to determine pool for rollback"
    return 1
  fi

  if ! find_be_kernels "${snap}" >/dev/null; then
    timed_prompt -d 10 \
      -m "$( colorize red "Snapshot ${snap} has no kernels, will not roll back" )"\
      -m "$( colorize red "Use a recovery shell to manually force rollback" )"
    return 1
  fi

  tput clear
  tput cnorm
  tput cup 0 0

  cat <<-EOF
	WARNING!!!

	You are attempting to roll back to the snapshot

		$( colorize "red" "${snap}" )

	This will DESTROY curent state and all newer snapshots.

	Type $( colorize "red" "ROLLBACK" ) to proceed with the rollback.

	Type any other text, or just press enter, to abort.

	Proceed $( colorize "red" "[No]" ) ?
	EOF

  decision="$( /libexec/zfsbootmenu-input )"
  if [ "${decision}" != "ROLLBACK" ]; then
    zdebug "aborting rollback by user request"
    return 0
  fi

  # Re-import pool read/write
  if ! set_rw_pool "${pool}"; then
    zerror "unable to set ${pool} read/write"
    return 1
  fi

  # Make sure keys are loaded
  CLEAR_SCREEN=1 load_key "${snap}"

  zdebug "will roll back ${snap}"
  if ! output="$( zfs rollback -r "${snap}" )"; then
    zerror "failed to roll back snapshot ${snap}"
    zerror "${output}"
    return 1
  fi
}

# arg1: ZFS filesystem
# arg2: default kernel path (omit to unset default)
# prints: nothing
# returns: 0 on success, 1 otherwise

set_default_kernel() {
  local fs kernel

  fs="$1"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  pool="${fs%%/*}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  # Make sure the pool is writable
  set_rw_pool "${pool}" || return 1
  CLEAR_SCREEN=1 load_key "${fs}"

  # Strip /boot/ to list only the file
  kernel="${2#/boot/}"

  # Restore nonspecific default when no kernel specified
  if [ -z "$kernel" ]; then
    zdebug "clearing default kernel"
    zfs inherit org.zfsbootmenu:kernel "${fs}" || return 1
  else
    zdebug "kernel set to ${kernel}"
    zfs set org.zfsbootmenu:kernel="${kernel}$" "${fs}" || return 1
  fi

  return 0
}

# arg1: ZFS filesystem
# prints: nothing
# returns: nothing

set_default_env() {
  local environment pool

  environment="${1}"
  if [ -z "${environment}" ] ; then
    zerror "environment is undefined"
    return 1
  fi
  zdebug "environment set to: ${environment}"

  pool="${environment%%/*}"
  zdebug "pool set to: ${pool}"
  if ! set_rw_pool "${pool}" ; then
    zerror "unable to set pool ${pool} read/write"
    return 1
  fi

  CLEAR_SCREEN=1 load_key "${pool}"

  if zpool set bootfs="${environment}" "${pool}" >/dev/null 2>&1 ; then
    BOOTFS="${environment}"
    zdebug "BOOTFS set to ${BOOTFS}"
  else
    zerror "unable to set bootfs=${environment} on ${pool}"
    return 1
  fi
}

# arg1: ZFS filesystem
# prints: nothing
# returns: 0 if kernels were found, 1 otherwise

find_be_kernels() {
  local fs mnt
  local kernel kernel_base labels version kernel_records
  local defaults def_kernel def_kernel_file

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  # Try to mount, just skip the list otherwise
  if ! mnt="$( mount_zfs "${fs}" )"; then
    zerror "unable to mount ${fs}"
    return 1
  fi

  mount_be_boot "${mnt}" "${fs}" >/dev/null 2>&1 || true

  # Check if /boot even exists in the environment
  if [ ! -d "${mnt}/boot" ]; then
    zdebug "${mnt}/boot not present"
    umount_be "${mnt}"
    return 1
  fi

  # Make sure the kernel list starts fresh
  kernel_records="${mnt/mnt/kernels}"
  : > "${kernel_records}"

  # shellcheck disable=SC2012,2086
  for kernel in $( ls \
      ${mnt}/boot/{{vm,}linu{x,z},kernel}{,-*} 2>/dev/null | sort -V ); do
    # Pull basename and validate
    kernel="${kernel##*/}"
    [ -e "${mnt}/boot/${kernel}" ] || continue
    zdebug "found ${mnt}/boot/${kernel}"

    # Kernel "base" extends to first hyphen
    kernel_base="${kernel%%-*}"
    # Kernel "version" is everything after base and may be empty
    version="${kernel#"${kernel_base}"}"
    version="${version#-}"
    zdebug "kernel version: ${version}"

    # initramfs images can take many forms, look for a sensible one
    labels=( "$kernel" )
    if [ -n "$version" ]; then
      labels+=( "$version" )
    fi

    local ext pfx lbl i
    # Use a mess of loops instead better brace expansions to control priorities
    for ext in {.img,""}{"",.{gz,bz2,xz,lzma,lz4,lzo,zstd}}; do
      for pfx in initramfs initrd; do
        for lbl in "${labels[@]}"; do
          for i in "${pfx}-${lbl}${ext}" "${pfx}${ext}-${lbl}"; do
            if [ -e "${mnt}/boot/${i}" ]; then
              zdebug "matching ${i} to ${kernel}"
              echo "${fs} /boot/${kernel} /boot/${i}" >> "${kernel_records}"
              break 4
            fi
          done
        done
      done
    done
  done

  # No further need for the mount
  umount_be "${mnt}"

  defaults="$( select_kernel "${fs}" )"

  # shellcheck disable=SC2034
  IFS=' ' read -r def_fs def_kernel def_initramfs <<<"${defaults}"

  def_kernel_file="${mnt/mnt/default_kernel}"

  # If no default kernel is found, there are no kernels; leave the BE
  # directory in the same state it would be in had no /boot existed
  if [ -z "${def_kernel}" ]; then
    zdebug "no default kernel found for ${fs}"
    rm -f "${kernel_records}" "${def_kernel_file}"
    return 1
  fi

  zdebug "default kernel set to ${def_kernel}"
  echo "${def_kernel##*/}" > "${def_kernel_file}"
  return 0
}

# arg1: ZFS filesystem
# prints: fs kernel initramfs
# returns: 0 if a kernel can be identified, 1 if not

select_kernel() {
  local zfsbe kernel_list specific_kernel kexec_args spec_kexec_args

  zfsbe="${1}"
  if [ -z "${zfsbe}" ]; then
    zerror "zfsbe is undefined"
    return 1
  fi
  zdebug "zfsbe set to ${zfsbe}"

  kernel_list="$( be_location "${zfsbe}" )/kernels"

  if [ ! -f "${kernel_list}" ]; then
    zerror "kernel list '${kernel_list}' missing"
    return 1
  fi

  # By default, select the last kernel entry
  kexec_args="$( tail -1 "${kernel_list}" )"

  # If a specific kernel is listed, prefer it when possible
  specific_kernel="$( zfs get -H -o value org.zfsbootmenu:kernel "${zfsbe}" )"
  if [ "${specific_kernel}" != "-" ]; then
    zdebug "org.zfsbootmenu:kernel set to ${specific_kernel}"
    while read -r spec_kexec_args; do
      local fs kernel initramfs
      IFS=' ' read -r fs kernel initramfs <<<"${spec_kexec_args}"
      if [[ "${kernel}" =~ ${specific_kernel} ]]; then
        zdebug "matched ${kernel} to ${specific_kernel}"
        kexec_args="${spec_kexec_args}"
        break
      fi
    done <<<"$( tac "${kernel_list}" )"
  fi

  zdebug "using kexec args: ${kexec_args}"
  echo "${kexec_args}"
}

# arg1: ZFS filesystem
# arg2: path for the mounted filesystem
# prints: discovered prefix for root= command-line argument

find_root_prefix() {
  local zfsbe_mnt zfsbe_fs prefix

  zfsbe_fs="${1}"
  if [ -z "${zfsbe_fs}" ]; then
    zerror "zfsbe_fs is undefined"
    return 1
  fi
  zdebug "zfsbe_fs set to ${zfsbe_fs}"

  zfsbe_mnt="${2}"
  if [ -z "${zfsbe_mnt}" ]; then
    zerror "zfsbe_mnt is undefined"
    return 1
  fi
  zdebug "zfsbe_mnt set to ${zfsbe_mnt}"

  # Not from the property org.zfsbootmenu:rootprefix (not authenticated, see
  # load_be_cmdline): os-release in BE tells
  if [ -n "${zfsbe_mnt}" ]; then
    prefix=$(
      # OS type is in ID and ID_LIKE variables; /etc supersedes /usr/lib
      unset ID ID_LIKE
      for osrel in ${zfsbe_mnt}/{usr/lib,etc}/os-release; do
        if [ -r "${osrel}" ]; then
          # shellcheck disable=SC1090
          . "${osrel}" >/dev/null 2>&1
        fi
      done

      for ostype in $ID $ID_LIKE; do
        case "$ostype" in
          void|ubuntu|debian|devuan|chimera)
            echo "root=zfs:"
            break
            ;;
          arch|artix)
            echo "zfs="
            break
            ;;
          gentoo|alpine)
            echo "root=ZFS="
            break
            ;;
          *)
            ;;
        esac
      done
    )

    if [ -n "${prefix}" ]; then
      zdebug "using os-release: ${prefix}"
      echo "${prefix}"
      return;
    fi
  fi

  # Just return a default
  zdebug "using default"
  echo "root=zfs:"
}

# arg1: ZFS KCL cache to validate
# returns: 0 if cache is valid, 1 otherwise

validate_cmdline_cache() {
  local cf
  cf="${1}"

  # Cache is trivially invalid when it fails to exist!
  [ -r "${cf}" ] || return 1

  # Otherwise, only the noresume flag can invalidate
  [ -e "${BASE}/noresume" ] || return 0

  # Cache is still valid if it was written after noresume flag
  [ "${cf}" -nt "${BASE}/noresume" ] && return 0

  # By default, cache is invalid
  return 1
}

# the boot environment's /etc/kernel/cmdline on one line, without comments
read_be_cmdline() {
  local mnt was_mounted=""

  grep -q "^${1} $( be_location "${1}" )/mnt " /proc/mounts && was_mounted=1
  mnt="$( mount_zfs "${1}" )" || return 1
  [ ! -r "${mnt}/etc/kernel/cmdline" ] || grep -v '^[[:space:]]*#' "${mnt}/etc/kernel/cmdline" | tr '\n' ' '
  [ -n "${was_mounted}" ] || umount_be "${mnt}"
}

# arg1: ZFS filesystem
# prints: kernel command line arguments
# returns: nothing

load_be_cmdline() {
  local fs args spl_hostid kcl cache rems adds

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "filesystem is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  cache="$( be_location "${fs}" )/cmdline"

  if [ -r "${BASE}/cmdline" ]; then
    # Always prefer a user-entered KCL
    zdebug "using ${BASE}/cmdline as command line for ${fs}"
    kcl_assemble < "${BASE}/cmdline"
    return
  elif [ -z "${ZBM_TARGET_KCL_OVERRIDE:-}${ZBM_TARGET_KCL_APPEND:-}${ZBM_TARGET_CONSOLE_ROTATE:-}${ZBM_TARGET_CONSOLE_FONT:-}${ZBM_TARGET_FBCON_MAP:-}" ] && validate_cmdline_cache "${cache}"; then
    # Otherwise, if the BE has a valid KCL cache, just assemble that
    zdebug "using cached KCL from ${cache} as command line for ${fs}"
    kcl_assemble < "${cache}"
    return
  fi

  # root= is ALWAYS controlled by ZFSBootMenu
  rems=( "root" )

  # Nothing is added by default
  adds=()

  if [ -n "${ZBM_TARGET_KCL_OVERRIDE:-}" ]; then
    zdebug "using ZBM_TARGET_KCL_OVERRIDE as command line for ${fs}"
    args="$(kcl_tokenize <<< "${ZBM_TARGET_KCL_OVERRIDE}")"
  else
    # From inside the encrypted boot environment only. The property
    # org.zfsbootmenu:commandline is not used: ZFS neither encrypts nor
    # authenticates properties
    args="$(read_be_cmdline "${fs}" | kcl_tokenize)" || args=""
    # Use a very basic default KCL if none is specified
    [ -n "${args}" ] || args="quiet loglevel=4"
  fi

  if [ -e "${BASE}/noresume" ]; then
    # Drop resume= arguments and append a noresume
    zdebug "${BASE}/noresume set, expunging from ${fs}"
    rems+=( "resume" )
    adds+=( "noresume" )
  fi

  # shellcheck disable=SC2154
  if [ "${zbm_set_hostid:-0}" -eq 1 ] && spl_hostid="$( get_spl_hostid )"; then
    zdebug "overriding spl_hostid and spl.spl_hostid for ${fs}"

    if [ "${spl_hostid}" = "0x00000000" ]; then
      # spl.spl_hostid=0 is a no-op; imports fall back to /etc/hostid. Dracut
      # writes spl_hostid to /etc/hostid to yield expected results. Others
      # (initramfs-tools, mkinitcpio) ignore this, but there isn't much else
      # that can be done with those systems.
      spl_hostid="spl_hostid=00000000"
    else
      # Using spl.spl_hostid sets a module parameter which takes precedence
      # over any /etc/hostid and should produce expected behavior everywhere
      spl_hostid="spl.spl_hostid=${spl_hostid}"
    fi

    rems+=( "spl_hostid" "spl.spl_hostid" )
    adds+=( "${spl_hostid}" )
  fi

  if [ -n "${ZBM_TARGET_CONSOLE_ROTATE:-}" ]; then
    adds+=( "fbcon=rotate:${ZBM_TARGET_CONSOLE_ROTATE}" )
  fi

  if [ -n "${ZBM_TARGET_CONSOLE_FONT:-}" ]; then
    adds+=( "fbcon=font:${ZBM_TARGET_CONSOLE_FONT}" )
  fi

  if [ -n "${ZBM_TARGET_FBCON_MAP:-}" ]; then
    adds+=( "fbcon=map:${ZBM_TARGET_FBCON_MAP}" )
  fi

  if [ -n "${ZBM_TARGET_KCL_APPEND:-}" ]; then
    while IFS= read -r _zbm_target_arg; do
      [ -n "${_zbm_target_arg}" ] && adds+=( "${_zbm_target_arg}" )
    done <<< "$(kcl_tokenize <<< "${ZBM_TARGET_KCL_APPEND}")"
    unset _zbm_target_arg
  fi

  # Write the cached command line, if possible
  zdebug "caching KCL for ${fs} at ${cache}"
  args="$( kcl_suppress "${rems[@]}" <<< "${args}" | kcl_append "${adds[@]}" )"
  printf "%s\n" "${args}" > "${cache}"

  kcl="$( kcl_assemble <<< "${args}" )"
  zdebug "assembled commandline: '${kcl}'"
  echo "${kcl}"
}

# arg1: pool name, empty to import all
# prints: nothing
# returns: 0 on success, 1 on failure

# Accepted environment variables
# import_policy=force: enable force importing of a pool
# read_write=1: import read-write, defaults to read-only
# rewind_to_checkpoint=1: enable --rewind-to-checkpoint

import_pool() {
  local pool import_args import_output

  pool="${1}"

  #shellcheck disable=SC2154
  if [ -n "${pool}" ]; then
    zdebug "pool set to ${pool}"
  elif [ -n "${rewind_to_checkpoint}" ]; then
    zerror "rewind only works on a specific pool"
    return 1
  else
    zdebug "attempting to import all pools"
    pool="-a"
  fi

  # Import /never/ mounts filesystems
  import_args=( "-N" )

  # shellcheck disable=SC2154
  if [ "${import_policy}" == "force" ]; then
    import_args+=( "-f" )
    zdebug "import_policy set: ${import_policy}"
  fi

  # shellcheck disable=SC2154
  if [ -n "${read_write}" ]; then
    import_args+=( "-o" "readonly=off" )
    zdebug "read_write set: ${read_write}"
  else
    import_args+=( "-o" "readonly=on" )
    zdebug "read_write unset"
  fi

  # shellcheck disable=SC2154
  if [ -n "${rewind_to_checkpoint}" ]; then
    import_args+=( "--rewind-to-checkpoint" )
    zdebug "rewind_to_checkpoint set: ${rewind_to_checkpoint}"
  fi

  zdebug "zpool import arguments: ${import_args[*]} ${pool}"

  import_output="$(
    zpool import "${import_args[@]}" "${pool}" 2>&1
  )"
  ret=$?

  if [ "$ret" -eq 0 ]; then
    zdebug "successful pool import"
  else
    spl_hostid="$( get_spl_hostid )"
    zdebug "import process failed with code ${ret}, apparent hostid ${spl_hostid:-unknown}"
    zdebug "${import_output}"
  fi

  return "${ret}"
}

# arg1: pool name
# prints: nothing
# returns: 0 on success, 1 on failure

export_pool() {
  local pool

  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  # shellcheck disable=SC2034
  status="$( zpool export "${pool}" )"
  ret=$?

  zdebug "${pool} export process return: ${ret}"

  return "${ret}"
}

# arg1: pool name
# prints: nothing
# returns: 0 on success, 1 on failure

rewind_checkpoint() {
  local pool checkpoint decision
  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  while read -r line; do
    case "$line" in
      checkpoint*)
        checkpoint="${line#checkpoint: }"
        ;;
    esac
  done <<<"$( zpool status "${pool}" )"

  [ -z "${checkpoint}" ] && return 1
  tput clear
  tput cnorm
  tput cup 0 0

  cat <<-EOF
	WARNING!!!

	Rewinding a checkpoint for the ZFS pool

		$( colorize "red" "${pool}" )

	can not be undone!

	If you choose to proceed, the pool will revert
	to the state recorded when the checkpoint was taken.

	Type $( colorize "red" "REWIND" ) to proceed with the checkpoint rewind.

	Type any other text, or just press enter, to abort.

	Proceed $( colorize "red" "[No]" ) ?
	EOF

  decision="$( /libexec/zfsbootmenu-input )"

  [ "${decision}" = "REWIND" ] || return 1

  rewind_to_checkpoint=yes force_export=yes set_rw_pool "${pool}"
  return $?
}

# prints: nothing
# returns: 0 if suspend device found, 1 otherwise

has_resume_device() {
  # These partition types come from the dracut 95resume module
  for stype in suspend swsuspend swsupend; do
    if blkid -t TYPE="${stype}" >/dev/null 2>&1; then
      zdebug "resume device: ${stype}"
      return 0
    fi
  done

  return 1
}

# getopts arguments:
# -d  prompt countdown/delay
# -p  prompt with countdown timer (%0.xd)
# -m+ message to be printed above the prompt, usable multiple times
# -r  message to be prefixed with [RETURN] (accept)
# -e  message to be prefixed with [ESCAPE] (reject)
#
# -m, -r, -e are print in the order they are passed into the function

timed_prompt() {
  local prompt delay message opt OPTIND

  while getopts "d:p:m:r:e:" opt; do
    case "${opt}" in
      d)
        delay="${OPTARG}"
        [ "${delay}" -gt 0 ] || return 0
        ;;
      p)
        prompt="${OPTARG}"
        ;;
      m)
        message+=( "${OPTARG}" )
        ;;
      r)
        message+=( "$( colorize green "[RETURN]" ) ${OPTARG}" )
        ;;
      e)
        message+=( "$( colorize red "[ESCAPE]" ) ${OPTARG}" )
        ;;
      *)
        ;;
    esac
  done

  [ -n "${delay}" ] || delay="30"
  [ -n "${prompt}" ] || prompt="Press $( colorize green "[RETURN]") or wait $( colorize yellow "%0.${#delay}d" ) seconds to continue"

  # Add a blank line between any messages and the prompt
  message+=( "" )

  local x y lines

  lines="${#message[@]}"

  [ "${lines}" -gt 0 ] || return 1

  tput civis
  HEIGHT=$( tput lines )
  WIDTH=$( tput cols )
  tput clear

  x=$(( ( (HEIGHT - 0 ) / 2 ) - lines ))
  [ "${x}" -lt 0 ] && x=0

  for line in "${message[@]}"; do
    short="$( decolorize "${line}" )"
    y=$(( (WIDTH - ${#short}) / 2 ))
    [ "${y}" -lt 0 ] && y=0
    tput cup $x $y
    echo -n -e "${line}"
    x=$(( x + 1 ))
    shift
  done

  for (( i=delay; i>0; i-- )); do
    # shellcheck disable=SC2059
    mes="$( printf "${prompt}" "${i}" )"
    short="$( decolorize "${mes}" )"
    y=$(( (WIDTH - ${#short}) / 2 ))
    [ "${y}" -lt 0 ] && y=0
    tput cup $x $y
    echo -ne "${mes}"

    # shellcheck disable=SC2162
    IFS='' read -s -N 1 -t 1 key
    # escape key
    if [ "$key" = $'\e' ]; then
      return 1
    # enter key
    elif [ "$key" = $'\x0a' ]; then
      return 0
    fi
  done

  return 0
}

# arg1: pool name
# prints: warning message
# returns: 0 on success, 1 on failure

resume_prompt() {
  local pool decision

  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  # Try to avoid importing writable when a resume device is found
  if has_resume_device; then
    # If NORESUME was already provided, never allow it to be taken back
    [ -r "${BASE}/noresume" ] && return 0

    # Make sure the warning is prominent
    tput clear
    tput cnorm
    tput cup 0 0

    cat <<-EOF
	WARNING!!!

	This system appears to have an active suspend partition.

	The action you are requesting requires the ZFS pool

	    $( colorize "red" "${pool}" )

	be imported read-write. Importing read-write and then resuming
	from an active suspend partition may DESTROY YOUR POOL.

	If you choose to proceed, ZFSBootMenu can attempt to remove any
	"resume=" arguments from your kernel command line and append a
	"noresume" argument to prevent your system from attempting to
	restore from the active suspend partition.

	Type $( colorize "green" "NORESUME" ) to proceed with the import, allowing ZFSBootMenu
	to add a "noresume" argument to your kernel command line.

	Type $( colorize "red" "DANGEROUS" ) to proceed with the import without allowing
	ZFSBootMenu to modify your kernel command line. Make sure to
	add the "noresume" argument yourself if necesary.

	Type any other text, or just press enter, to abort.

	Proceed $( colorize "red" "[No]" ) ?
	EOF

    decision="$( /libexec/zfsbootmenu-input )"

    if [ "${decision}" = "DANGEROUS" ]; then
      return 0
    elif [ "${decision}" = "NORESUME" ]; then
      : > "${BASE}/noresume"
      return 0
    else
      return 1
    fi
  fi

  return 0
}

# arg1: filesystem name
# prints: nothing
# returns: 0 when filesystem is snapshot, 1 otherwise

is_snapshot() {
  local snapshot

  snapshot="${1}"
  if [ -z "${snapshot}" ]; then
    zerror "snapshot is undefined"
    return 1
  fi

  if [[ "${snapshot}" =~ @ ]]; then
    return 0
  else
    return 1
  fi
}

# arg1: pool name
# prints: nothing
# returns: 0 when pool is writable, 1 otherwise

is_writable() {
  local pool roflag

  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  # Pool is not writable if the property can't be read
  roflag="$( zpool get -H -o value readonly "${pool}" 2>/dev/null )" || return 1
  zdebug "${pool} readonly property: ${roflag}"

  if [ "${roflag}" = "off" ]; then
    return 0
  fi

  # Otherwise, pool is not writable
  return 1
}

# arg1: pool name
# prints: nothing
# returns: 0 on success, 1 on failure

set_rw_pool() {
  local pool ret

  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  # If force_export is set, skip evaluating if the pool is already read-write
  # shellcheck disable=SC2154
  [ -n "${force_export}" ] || ! is_writable "${pool}" || return 0

  zdebug "${pool} is not already writable"

  if grep -q "${pool}" "${BASE}/degraded" >/dev/null 2>&1; then
    zdebug "prohibited: ${BASE}/degraded is set"
    timed_prompt -d 10 \
      -m "$( colorize red "Operation prohibited" )" \
      -m "Pool '$( colorize cyan "${pool}" )' cannot be imported $( colorize red "read-write" )"
    return 1
  fi

  resume_prompt "${pool}" || return 1

  if export_pool "${pool}" ; then
    read_write=yes import_pool "${pool}"
    ret=$?

    zdebug "import_pool: ${ret}"

    return ${ret}
  fi

  return 1
}

# arg1: pool name
# prints: nothing
# returns: 0 on success, 1 on failure

set_ro_pool() {
  local pool ret

  pool="${1}"
  if [ -z "${pool}" ]; then
    zerror "pool is undefined"
    return 1
  fi
  zdebug "pool set to ${pool}"

  if export_pool "${pool}" ; then
    read_write='' import_pool "${pool}"
    ret=$?

    zdebug "import_pool: ${ret}"

    return ${ret}
  fi

  return 1
}


# arg1: ZFS filesystem or snapshot
# prints: name of encryption root, if present
# returns: 0 if system has an encryption root, 1 otherwise

be_has_encroot() {
  local fs pool encroot

  fs="${1%@*}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  pool="${fs%%/*}"

  if [ "$( zpool list -H -o feature@encryption "${pool}" )" != "active" ]; then
    zdebug "feature@encryption not active on ${pool}"
    echo ""
    return 1
  fi

  if encroot="$( zfs get -H -o value encryptionroot "${fs}" 2>/dev/null )"; then
    zdebug "${fs} encryptionroot property: ${encroot}"
    if [ "${encroot}" != "-" ]; then
      echo "${encroot}"
      return 0
    fi
  fi

  echo ""
  return 1
}

# arg1: ZFS filesystem
# prints: name of encryption root, iff filesystem is locked
# returns: 0 if filesystem is locked, 1 otherwise

be_is_locked() {
  local fs keystatus encroot

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  if encroot="$( be_has_encroot "${fs}" )"; then
    zdebug "${encroot} discovered as encryption root for ${fs}"
    keystatus="$( zfs get -H -o value keystatus "${encroot}" )"
    zdebug "${encroot} keystatus: ${keystatus}"
    case "${keystatus}" in
      unavailable)
        echo "${encroot}"
        return 0;
        ;;
      *)
        ;;
    esac
  fi

  echo ""
  return 1
}

# arg1: BE key source
# prints: value of org.zfsbootmenu:keysource for BE, iff it is a valid filesystem
# returns: 0 iff the value is defined, not empty and is a valid filesystem

be_keysource() {
  local fs keysrc

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  if ! keysrc="$( zfs get -H -o value org.zfsbootmenu:keysource "${fs}" )"; then
    zwarn "failed to read org.zfsbootmenu:keysource on ${fs}"
    echo ""
    return 1
  fi

  if [ "${keysrc}" = "-" ] || [ -z "${keysrc}" ]; then
    echo ""
    return 1;
  fi

  if ! zfs list -o name -H "${keysrc}" >/dev/null 2>&1; then
    zdebug "keysource ${keysrc} for ${fs} is not a filesystem"
    echo ""
    return 1;
  fi

  echo "${keysrc}"
  return 0
}

# arg1: ZFS filesystem
# arg2: key location
# prints: nothing
# returns: 0 iff a key was cached

cache_key() {
  local fs mnt ret mutex keycache
  local ksmount relkeyloc keypath keylocation keyfile keydir keysrc

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  keylocation="${2}"
  if [ -z "${keylocation}" ]; then
    zerror "keylocation is undefined"
    return 1
  fi
  zdebug "keylocation set to ${keylocation}"

  # Strip scheme if it exists
  keyfile="${keylocation#file://}"
  # Make file relative to root
  keyfile="${keyfile#/}"

  if [ "${keyfile}" = "${keylocation}" ] || [ -z "${keyfile}" ]; then
    # No change or no file => keylocation is not a file => nothing to cache
    return 1;
  fi

  # Make sure a key source is defined
  if ! keysrc="$( be_keysource "${fs}" )"; then
    zdebug "no key source found for $fs"
    return 1
  fi

  keycache="${BASE}/.keys/${keysrc}"
  mutex="${keycache}/.cachemutex.$$"

  if [ -e "${mutex}" ]; then
    # Attempting to load key source could lead to infinite recursion
    # Break the chain by only attempting to cache if not previously attempted
    zdebug "will not repeat cache attempt for ${keysrc}:${keyfile}"
    return 1
  fi

  # Populate the cache if possible
  zdebug "attempting to cache ${keysrc}:${keyfile}"

  if ! mkdir -p "${keycache}"; then
    return 1
  fi

  # Make sure to touch the cache mutex
  : > "${mutex}"
  if [ ! -e "${mutex}" ]; then
    zerror "failed to acquire mutex ${mutex}"
    return 1
  fi

  if ! load_key "${keysrc}"; then
    # Key failed to load, clean up mutex
    zwarn "failed to load key for ${keysrc}"
    rm -f "${mutex}"
    return 1
  fi

  if ! mnt="$( mount_zfs "${keysrc}" )"; then
    # Mount failed (this shouldn't happen), clean up mutex
    zerror "failed to mount ${keysrc}"
    rm -f "${mutex}"
    return 1
  fi

  relkeyloc=""
  if ksmount="$(zfs get -o value -H mountpoint "${keysrc}" )"; then
    case "${ksmount}" in
      none|legacy)
        zdebug "no discernable mountpoint for ${keysrc}, using only absolute key path"
        ;;
      /*)
        # For absolute mountpoints, strip the root
        ksmount="${ksmount#/}"

        # Key location relative to expected mountpoint of keysource
        relkeyloc="${keyfile#"${ksmount}"}"
        relkeyloc="${relkeyloc#/}"

        zdebug "${keysrc} mounts at ${ksmount}, trying relative path ${relkeyloc}"

        if [ "${relkeyloc}" = "${keyfile}" ]; then
          # If location isn't different, there is no relative location
          relkeyloc=""
          zdebug "relative path ${relkeyloc} matches absolute, ignoring"
        fi
        ;;
      *)
        zwarn "ignoring nonsense mountpoint ${ksmount} on filesystem ${keysrc}"
        ;;
    esac
  fi

  if [ -n "${relkeyloc}" ] && [ -e "${mnt}/${relkeyloc}" ]; then
    # Prefer a path relative to the expected mountpoint of the keysource
    keypath="${mnt}/${relkeyloc}"
    zdebug "caching key from mount-relative path ${keysrc}:${relkeyloc}"
  elif [ -e "${mnt}/${keyfile}" ]; then
    keypath="${mnt}/${keyfile}"
    zdebug "caching key from absolute path ${keysrc}:${keyfile}"
  else
    keypath=""
    zdebug "no key found at ${keysrc}:${keyfile}"
  fi

  ret=1
  if [ -n "${keypath}" ]; then
    # Cache target is always full path below fs cache root
    keydir="${keyfile%/*}"
    if [ "${keydir}" != "${keyfile}" ] && [ -n "${keydir}" ]; then
      mkdir -p "${keycache}/${keydir}"
    fi

    if cp "${keypath}" "${keycache}/${keyfile}"; then
      zdebug "copied key ${keypath} to ${keycache}/${keyfile}"
      ret=0
    else
      zerror "failed to copy ${keypath} to ${keycache}/${keyfile}"
    fi
  fi

  # Clean up mount and mutex
  umount_be "${mnt}"
  rm -f "${mutex}"
  return $ret
}

# arg1: ZFS filesystem
# prints: nothing
# returns: 0 on success, 1 on failure
#
# NOTE: this function should *not* be called from a subshell

load_key() {
  local fs encroot key keypath keyformat keylocation keysource _hook

  fs="${1}"
  keypath=""
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  # Nothing to do if filesystem is not locked
  if ! encroot="$( be_is_locked "${fs}" )" || [ -z "$encroot" ]; then
    return 0
  fi

  # Run early load_key hooks, if they exist
  if [ -d /libexec/load_key.d ]; then
    for _hook in /libexec/load_key.d/*; do
      local _hook_rc

      zinfo "Processing hook: ${_hook}"
      [ -x "${_hook}" ] || continue
      ZBM_ZFSBOOTMENU_BOOTFS="${BOOTFS:-}" "${_hook}" "${encroot}"
      _hook_rc=$?
      if [ "${_hook_rc}" -eq 2 ]; then
        zdebug "load-key hook '${_hook}' skipped default prompt for '${encroot}'"
        return 1
      fi
      if [ "${_hook_rc}" -ne 0 ]; then
        zwarn "load-key hook '${_hook}' failed for '${encroot}', aborting load attempt"
        return 1
      fi
    done
    unset _hook
  fi

  # A hook may have loaded the key itself (osx-over-proxmox handover with
  # keylocation=prompt): then there is nothing to prompt for
  if ! be_is_locked "${fs}" >/dev/null 2>&1; then
    zdebug "a load-key hook unlocked ${encroot}"
    return 0
  fi

  # Default to 0 when unset
  [ -n "${CLEAR_SCREEN}" ] || CLEAR_SCREEN=0
  [ -n "${NO_CACHE}" ] || NO_CACHE=0

  # If something goes wrong discovering key location, just prompt
  if ! keylocation="$( zfs get -H -o value keylocation "${encroot}" )"; then
    zdebug "failed to read keylocation on ${encroot}"
    keylocation="prompt"
  fi

  if [ "${keylocation}" = "prompt" ]; then
    zdebug "prompting for passphrase for ${encroot}"
    if [ "${CLEAR_SCREEN}" -eq 1 ] ; then
      tput clear
      tput cup 0 0
    fi

    zfs load-key -L prompt "${encroot}"
    return $?
  fi

  # Strip file path, relative to root
  key="${keylocation#file://}"
  key="${key#/}"

  if [ -e "/${key}" ]; then
    # Prefer the actual path to the key file
    keypath="/${key}"
  elif keysource="$( be_keysource "${fs}" )" && ! [ "${NO_CACHE}" -eq 1 ]; then
    # Otherwise, try to pre-seed a cache location
    # Don't care if this succeeds because it may already be cached
    cache_key "${fs}" "${keylocation}"
    # Cache loading may have unlocked this BE, don't try again
    if ! be_is_locked "${fs}" >/dev/null 2>&1; then
      zdebug "cache attempt has unlocked ${encroot}"
      return 0
    fi

    # If the cached key exists, prefer it
    if [ -e "${BASE}/.keys/${keysource}/${key}" ]; then
      keypath="${BASE}/.keys/${keysource}/${key}"
      zdebug "cached key path for $fs is ${keypath}"
    fi
  fi

  # Load a key from a file, if possible and necessary
  if [ -e "${keypath}" ] && be_is_locked "${fs}" >/dev/null 2>&1; then
    if zfs load-key -L "file://${keypath}" "${encroot}"; then
      zdebug "unlocked ${encroot} from key at ${keypath}"
      return 0
    fi
  fi

  # Otherwise, try to prompt for "passphrase" keys
  keyformat="$( zfs get -H -o value keyformat "${encroot}" )" || keyformat=""
  if [ "${keyformat}" != "passphrase" ]; then
    zdebug "unable to load key with format ${keyformat} for ${encroot}"
    return 1
  fi

  if [ "${CLEAR_SCREEN}" -eq 1 ] ; then
    tput clear
    tput cup 0 0
  fi

  zdebug "prompting for passphrase for ${encroot}"
  zfs load-key -L prompt "${encroot}"
  return $?
}

# arg1: ZFS filesystem
# prints: The base path to this filesystem for use by ZFSBootMenu functions, with out a trailing /
# returns: nothing

be_location() {
  local fs beloc
  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  local beloc="${BASE}/environments/${fs}"
  mkdir -p "${beloc}"
  echo "${beloc}"
}

# arg1: ZFS filesystem
# prints: nothing
# returns: nothing

zfs_chroot() {
  local fs

  fs="${1}"
  if [ -z "${fs}" ]; then
    zerror "fs is undefined"
    return 1
  fi
  zdebug "fs set to ${fs}"

  tput clear
  tput cnorm

  zdebug "chroot environment: ${fs}"
  /bin/bash -c "zfs-chroot ${fs}"
}


# arg1: message
# prints: nothing
# returns: nothing

emergency_shell() {
  local skip mp fs

  tput clear
  tput cnorm
  stty echo

  cat <<-EOF
	$( colorize green "emergency shell")${1:+: $1}

	type '$(colorize red "help")' for online documentation
	type '$( colorize red "exit")' to return to ZFSBootMenu

	EOF

  command -v efibootmgr >/dev/null 2>&1 && mount_efivarfs "rw" 

  # -i (interactive) mode will source $HOME/.bashrc
  /bin/bash -i

  # shellcheck disable=SC2034
  while read -r skip mp fs skip ; do
    if [ "${fs}" == "zfs" ]; then
      umount "${mp}"
      zdebug "unmounting: ${mp}"
    fi
  done < /proc/self/mounts

  # always remount as read-only
  mount_efivarfs 
}

# prints: zpool list and zfs property list
# returns: nothing

zreport() {
  local ZBMTAG
  if [ -r "/etc/zbm-commit-hash" ]; then
    read -r ZBMTAG < /etc/zbm-commit-hash
    echo -e "ZFSBootMenu version: ${ZBMTAG}\n"
  fi
  uname -a
  echo -e "\n# modinfo"
  echo "$( modinfo -F filename spl ): $( modinfo -F version spl )"
  echo "$( modinfo -F filename zfs ): $( modinfo -F version zfs )"
  echo -e "\n# zfs version"
  zfs version
  echo -e "\n# zpool list"
  zpool list
  echo -e "\n# zfs list"
  zfs list -o name,mountpoint,encroot,keystatus,keylocation,org.zfsbootmenu:keysource
}

# arg1: hook root spec, as <device>//<path>
# prints: nothing
# returns: 0 iff device and path are valid

import_zbm_hooks() {
  local hook_root hook_fs hook_path hook_mount hdir hsrc hfile

  hook_root="${1}"
  if [ -z "${hook_root}" ]; then
    zerror "hook root is not defined"
    return 1
  fi

  hook_fs="${hook_root%//*}"
  if [ -z "${hook_fs}" ] || [ "${hook_fs}" = "${hook_root}" ]; then
    zerror "unable to find hook device: '${hook_root}' is malformed"
    return 1
  fi

  hook_path="${hook_root##*//}"
  if [ -z "${hook_path}" ] || [ "${hook_path}" = "${hook_root}" ]; then
    zerror "unable to find hook path: '${hook_root}' is malformed"
    return 1
  fi

  hook_mount="${BASE}/.external_hooks"
  mkdir -p "${hook_mount}"
  if ! mount -r "${hook_fs}" "${hook_mount}"; then
    zerror "failed to mount hook filesystem ${hook_fs}"
    return 1
  fi

  for hdir in early-setup.d setup.d teardown.d; do
    hsrc="${hook_mount}/${hook_path}/${hdir}"
    [ -d "${hsrc}" ] || continue
    mkdir -p "/libexec/${hdir}"
    for hfile in "${hsrc}"/*; do
      [ -f "${hfile}" ] || continue
      if ! cp "${hfile}" "/libexec/${hdir}" >/dev/null 2>&1; then
        zwarn "failed to copy user hook ${hfile}"
      fi
    done
  done

  umount "${hook_mount}"

  return 0
}

# arg1: directory path
# prints: nothing
# returns: 0 if the directory is a mountpoint, 1 if directory is not a mountpoint

is_mountpoint() {
  local mount_path dev path opts

  if command -v mountpoint >/dev/null 2>&1; then
    mountpoint -q "${1}"
    return
  fi

  if ! mount_path="$(readlink -f "${1}")"; then
    zerror "parent of ${1} does not exist"
    return 1
  fi

  if [ ! -r /proc/self/mounts ]; then
    zerror "unable to read mount database"
    return 1
  fi

  # shellcheck disable=SC2034
  while read -r dev path opts; do
    path="$(readlink -f "${path}")" || continue
    [ "${path}" = "${mount_path}" ] && return 0
  done < /proc/self/mounts

  return 1
}

# args: none
# prints: nothing
# returns: 0 if EFI is detected, 1 if not

is_efi_system() {
  [ -d /sys/firmware/efi ] && return 0
  return 1
}


# arg1: 'ro' or 'rw' to mount or remount efivarfs in that desired mode
# arg2: optional mountpoint
# prints: nothing
# returns: 0 on success, 1 on failure, 2 if unsupported

mount_efivarfs() {
  local efivar_state efivar_location

  efivar_state="${1:-ro}"
  efivar_location="${2:-/sys/firmware/efi/efivars}"

  if ! is_efi_system ; then
    zdebug "efivarfs unsupported"
    return 2
  elif is_mountpoint "${efivar_location}" >/dev/null 2>&1 ; then
    zdebug "remounting '${efivar_location}' '${efivar_state}'"
    # remounting is cheap enough that it's not worth detecting the current state
    mount -t efivarfs efivarfs "${efivar_location}" -o "remount,${efivar_state}"
  else
    zdebug "mounting '${efivar_location}' '${efivar_state}'"
    mount -t efivarfs efivarfs "${efivar_location}" -o "${efivar_state}"
  fi
}

# arg1: ZFS filesystem, unlocked
# Older installations keep the kernel options in org.zfsbootmenu:commandline,
# which is no longer read. Offers to move them into the boot environment.
# returns: nothing

import_be_cmdline() {
  local fs prop pool

  fs="${1}"
  pool="${fs%%/*}"
  prop="$( read_kcl_prop "${fs}" 2>/dev/null )"
  { [ -n "${prop}" ] && [ "${prop}" != "-" ]; } || return 0
  [ -z "$( read_be_cmdline "${fs}" )" ] || return 0

  ui_clear
  ui_print " $( ui_bold "Kernel options of ${fs}" ) are in a ZFS property, which anyone with the disk can change:\n"
  printf '   %s\n' "$( ui_clean "${prop}" )" >"${UI_TTY}"
  ui_yes "Move them into the encrypted system (/etc/kernel/cmdline)" "Start without them" || return 0
  if set_rw_pool "${pool}" >/dev/null 2>&1 && NO_CACHE=1 load_key "${fs}" >/dev/null 2>&1 \
    && allow_rw=1 mount_zfs "${fs}" >/dev/null; then
    mkdir -p "$( be_location "${fs}" )/mnt/etc/kernel"
    printf '%s\n' "${prop}" > "$( be_location "${fs}" )/mnt/etc/kernel/cmdline" || ui_print " $( ui_warn "Not written." )"
    umount_be "$( be_location "${fs}" )/mnt"
  else
    ui_print " $( ui_warn "The pool could not be opened for writing; starting without these options." )"
    sleep 4
  fi
  set_ro_pool "${pool}" >/dev/null 2>&1
  NO_CACHE=1 load_key "${fs}" >/dev/null 2>&1
}

# prints: datasets that hold a system, by name; readable while locked

list_systems() {
  zfs list -H -o name,mountpoint,org.zfsbootmenu:active -t filesystem 2>/dev/null \
    | awk -F'\t' '($2 == "/" && $3 != "off") || ($2 == "legacy" && $3 == "on") { print $1 }'
}

# a system on a LUKS volume was chosen at a trusted start
luks_default() {
  local d
  for d in $( blkid -c /dev/null -t TYPE=crypto_LUKS -o device | grep -v '^/dev/zd' ); do
    cryptsetup luksDump --dump-json-metadata "${d}" 2>/dev/null \
      | jq -e --arg t "${ZBM_CLEVIS_TAG:-}" 'any(.tokens[]; .type == "zbm-state" and .tag == $t and (.root // "") != "")' >/dev/null && return 0
  done
  return 1
}

# Which system to unlock, for when neither the options nor the pool say it.
# arg1: "ask" to list them in any case
# Sets BOOTFS. returns: 1 for the shell, 3 to look outside ZFS, 4 undecided

choose_system() {
  local -a systems items
  local fs

  mapfile -t systems < <( list_systems )
  if [ "${1}" != ask ]; then
    if [ "${#systems[@]}" -eq 0 ]; then
      outside_zfs && return 3
      return 4
    elif [ "${#systems[@]}" -eq 1 ]; then
      BOOTFS="${systems[0]}"
      return 0
    fi
    # ZBM_OTHER: the operator has just come from that system to see the others
    if [ -z "${ZBM_OTHER:-}" ] && luks_default; then return 3; fi
    [ "${ZBM_AUTO_BOOT:-0}" != 1 ] || return 4
  fi
  for fs in "${systems[@]}"; do
    case "$( zfs get -H -o value keystatus "${fs}" )" in
      unavailable) items+=( "${fs}  (locked)" ) ;;
      available) items+=( "${fs}" ) ;;
      *) items+=( "${fs}  (not encrypted)" ) ;;
    esac
  done
  if outside_zfs; then items+=( "Systems outside ZFS" ); fi
  local title="Boot which system"
  [ "${1}" = ask ] || title="${title} (also from now on)"
  UI_EXTRA="" ui_pick "${title}" "${items[@]}" || return 1
  [ "${UI_CHOICE}" -lt "${#systems[@]}" ] || return 3
  BOOTFS="${systems[UI_CHOICE]}"
  # the list said what it is
  ZBM_PLAIN_OK="${BOOTFS}"
}

# arg1: snapshot of a boot environment
# Clones it with everything below it that has the same snapshot, and its separate
# /boot, next to the original. The original stays as it is.
# Sets CLONED_BE. returns: 0 on success

clone_be() {
  local snap fs tag target src dst boot prop value canmount n
  local -a opts

  snap="${1}"
  fs="${snap%@*}"
  tag="${snap#*@}"
  target="${fs}_${tag}"
  n=1
  while zfs list "${target}" >/dev/null 2>&1; do n=$(( n + 1 )); target="${fs}_${tag}_${n}"; done
  boot="$( be_boot_dataset "${fs}" )"

  set_rw_pool "${fs%%/*}" >/dev/null 2>&1 || return 1
  NO_CACHE=1 load_key "${fs}" >/dev/null 2>&1 || return 1

  while read -r src; do
    [ -n "${src}" ] || continue
    src="${src%@*}"
    case "${src}" in
      "${fs}" | "${fs}"/*) dst="${target}${src#"${fs}"}" ;;
      *) dst="${src%/*}/${target##*/}" ;;
    esac
    opts=()
    canmount=""
    while IFS=$'\t' read -r prop value; do
      case "${prop}" in
        canmount) canmount="${value}" ;;
        "" | keylocation | latchset.clevis:*) ;;
        *) opts+=( -o "${prop}=${value}" ) ;;
      esac
    done <<<"$( zfs get -H -o property,value -s local,received all "${src}" )"
    # never mounted by itself, whatever the original says
    if [ "${src}" = "${fs}" ] || [ "${src}" = "${boot}" ]; then canmount=noauto; fi
    [ -z "${canmount}" ] || opts+=( -o "canmount=${canmount}" )
    if ! zfs clone "${opts[@]}" "${src}@${tag}" "${dst}" 2>&1; then
      zerror "cannot clone ${src}@${tag}"
      zfs destroy -r "${target}" >/dev/null 2>&1
      return 1
    fi
  done <<<"$( zfs list -H -o name -t snapshot -r "${fs}" | grep "@${tag}\$"
    case "${boot}" in "" | "${fs}"/*) ;; *) zfs list -H -o name "${boot}@${tag}" 2>/dev/null ;; esac )"
  CLONED_BE="${target}"
}

# arg1: unlocked encryption root; empty: the systems without encryption
# One list of every system and kernel under it, the preferred one first, and one of
# their snapshots; sets CHOSEN_KERNEL
# returns: 1 for the shell, 5 for another system (offered with UI_OTHER)

choose_be_kernel() {
  local fs line root def snaps note plain
  local -a systems records items snapshots shown

  root="${1}"
  plain="$( [ -n "${root}" ] || echo "  (not encrypted)" )"
  while read -r fs; do
    [ -n "${fs}" ] && [ "$( be_has_encroot "${fs}" )" = "${root}" ] || continue
    find_be_kernels "${fs}" >/dev/null 2>&1 || continue
    systems+=( "${fs}" )
    def="$( select_kernel "${fs}" )"
    while read -r line; do
      records+=( "${line}" )
      line="${line#* /boot/}"; line="${line%% *}"
      items+=( "${fs#"${root}"/}  ${line#vmlinu[xz]-}${plain}" )
    done <<<"$( echo "${def}"; tac "$( be_location "${fs}" )/kernels" | grep -vxF "${def}" )"
  done <<<"$( echo "${BOOTFS}"; list_systems | grep -vxF "${BOOTFS}" )"

  while read -r line; do
    for fs in "${systems[@]}"; do
      [ "${line%@*}" != "${fs}" ] || snapshots+=( "${line}" )
    done
  done <<<"$( zfs list -H -o name -t snapshot -S creation -r ${root:+"${root}"} 2>/dev/null )"

  note=""
  snaps=""
  for line in "${snapshots[@]}"; do
    shown+=( "${line#"${root}"/}  $( date -d "@$( zfs get -Hp -o value creation "${line}" )" '+%Y-%m-%d %H:%M' )" )
  done
  while :; do
    if [ -z "${snaps}" ]; then
      UI_EXTRA="$( [ "${#snapshots[@]}" -eq 0 ] || echo "z Snapshots;" )${UI_OTHER:+a Another pool or LUKS}" \
        ui_pick "Boot" "${items[@]}" || return 1
      case "${UI_CHOICE}" in
        a) return 5 ;;
        z) snaps=1; continue ;;
      esac
      CHOSEN_KERNEL="${records[UI_CHOICE]}"
      ZBM_PLAIN_OK="${CHOSEN_KERNEL%% *}"
      return 0
    fi
    UI_EXTRA="b Back" ui_pick "${note:-Boot a copy of a snapshot (the original stays)}" "${shown[@]}" || return 1
    note=""
    [ "${UI_CHOICE}" != b ] || { snaps=""; continue; }
    line="${snapshots[UI_CHOICE]}"
    if ! find_be_kernels "${line}" >/dev/null 2>&1; then
      note="${line##*/} has no kernel (a separate /boot needs the same snapshot)"
    elif ! clone_be "${line}" >/dev/null || ! find_be_kernels "${CLONED_BE}" >/dev/null 2>&1; then
      note="${line##*/} could not be copied"
    else
      BOOTFS="${CLONED_BE}"
      ZBM_PLAIN_OK="${CLONED_BE}"
      CHOSEN_KERNEL="$( select_kernel "${CLONED_BE}" )"
      return 0
    fi
  done
}
