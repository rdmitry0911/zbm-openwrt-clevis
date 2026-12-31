#!/bin/bash
# What the disks hold, by type only: nothing is opened or mounted here.

# LUKS volumes; the ones inside zvols belong to virtual machines
have_luks() { blkid -c /dev/null -t TYPE=crypto_LUKS -o device | grep -qv '^/dev/zd'; }

# plain_volumes [vfat]: kernel names (vda2, dm-3) of volumes with a filesystem that can
# hold a system. What lies on an opened LUKS volume is among them, too.
plain_volumes() {
  local p d
  blkid -c /dev/null | sed -nE "s#^(/dev/[^:]+):.* TYPE=\"(ext[234]|xfs|btrfs|f2fs${1:+|$1})\".*#\1#p" | while read -r p; do
    case "${p}" in
      /dev/zd* | /dev/loop* | /dev/ram* | /dev/mtdblock*) ;;
      /dev/mapper/*)
        for d in /sys/class/block/dm-*; do
          [ "$(cat "${d}/dm/name" 2>/dev/null)" != "${p#/dev/mapper/}" ] || printf '%s\n' "${d##*/}"
        done ;;
      *) printf '%s\n' "${p##*/}" ;;
    esac
  done
}

# is there anything beside the pools? LVM may not be active yet
outside_zfs() { have_luks || [ -n "$(blkid -c /dev/null -t TYPE=LVM2_member -o device)$(plain_volumes)" ]; }

# Automatic starts of unencrypted systems: only where nothing is unlocked by itself,
# so there is no trusted state a planted system could borrow.
auto_plain() { [ "${ZBM_CLEVIS_DECRYPT:-yes}" != yes ]; }
