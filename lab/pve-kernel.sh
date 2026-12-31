# ZBM_KERNEL=pve (aarch64): the boot environment on Proxmox VE's own arm64
# kernel instead of OpenWrt's armsr one, for machines the 6.12 armsr kernel
# cannot drive at all (Snapdragon X2 "Glymur" laptops: their clocks, pinctrl,
# interconnects and I2C-HID keyboards need Linux 7.3).
#
# - kernel: proxmox-kernel-<ver>-pve-signed (an EFI zboot image), the same one
#   the installed system boots, so kexec hands over between equals (CPU
#   hotplug, KEXEC_FILE, linux,uefi-secure-boot written by its own EFI stub);
# - modules: those the device trees in PVE_DTBS need (their compatibles
#   matched against the kernel's modules.alias, dependencies first) plus
#   PVE_BASE_MODULES (disks, USB, NICs, Wi-Fi, ZFS), flat in
#   /lib/modules/<krel> for OpenWrt's kmodloader, listed in
#   /etc/modules.d/30-pve-kernel; OpenWrt's own kmods are dropped;
# - ZFS: Proxmox's zfs.ko (2.4.4-pve1 in 7.3.5-1); OpenZFS userspace only is
#   built here (OPENZFS_REF zfs-2.4.4);
# - device trees: built from the Linux release the kernel follows, in the UKI
#   as .dtbauto with .hwids (systemd-stub 257 installs one only on a machine
#   whose SMBIOS HWIDs match: everything else boots on ACPI as before);
# - PVE_EXTRA_MODULES_DIR: out-of-tree .ko files for exactly this kernel,
#   added to the set; one named like a kernel module replaces it (Snapdragon
#   X2: tpm_qcom_qsee.ko, the firmware TPM through QSEECOM, and pmic_glink.ko
#   that waits for its platform device; osx-over-proxmox tools/).

PVE_KERNEL_VERSION="${PVE_KERNEL_VERSION:-7.3.5-1}"
PVE_KREL="${PVE_KREL:-${PVE_KERNEL_VERSION}-pve}"
PVE_KERNEL_DEB="${PVE_KERNEL_DEB:-proxmox-kernel-${PVE_KREL}-signed_${PVE_KERNEL_VERSION}_arm64.deb}"
PVE_KERNEL_URL="${PVE_KERNEL_URL:-http://download.proxmox.com/debian/pve/dists/trixie/pve-no-subscription/binary-arm64/${PVE_KERNEL_DEB}}"
PVE_KERNEL_HASH="${PVE_KERNEL_HASH:-}"            # sha256 of the .deb (Packages of pve-no-subscription)
PVE_LINUX_VERSION="${PVE_LINUX_VERSION:-7.3.5}"   # device tree sources
PVE_LINUX_URL="${PVE_LINUX_URL:-https://cdn.kernel.org/pub/linux/kernel/v${PVE_LINUX_VERSION%%.*}.x/linux-${PVE_LINUX_VERSION}.tar.xz}"
PVE_LINUX_HASH="${PVE_LINUX_HASH:-8f293f83d54f0b7b9be56863ebc5e4ea79d73e530b4ae55c572be97ef39f0990}"
PVE_DTBS="${PVE_DTBS:-qcom/glymur-asus-zenbook-a16-ux3607oa}"
PVE_HWIDS_DIR="${PVE_HWIDS_DIR:-${TOPDIR}/hwids/aa64}"
PVE_EXTRA_MODULES_DIR="${PVE_EXTRA_MODULES_DIR:-}"
# what the armsr image carries as kmods (disks, USB, NICs, Wi-Fi), here from the PVE kernel;
# the Wi-Fi ciphers too (ccm/gcm: mac80211 allocates them per key at runtime, and
# without ccm(aes) every WPA2 pairwise key fails with -ENOENT, reported by
# wpa_supplicant as "4-Way Handshake failed - pre-shared key may be incorrect")
PVE_BASE_MODULES="${PVE_BASE_MODULES:-zfs spl nvme ahci xhci_pci xhci_plat_hcd usbhid hid_generic \
  hid_multitouch i2c_hid_of usb_storage uas e1000e igb ixgbe ixgbevf i40e iavf ice atlantic tg3 r8169 \
  usbnet asix ax88179_178a cdc_ether cdc_ncm rtl8150 r8152 cfg80211 mac80211 iwlwifi iwldvm iwlmvm \
  mt7921e mt7925e rtw89_8852be rtw89_8852ce rtw88_8822ce ath11k_pci ath12k qrtr qrtr_mhi ath12k_wifi7 virtio_gpu overlay isofs nls_utf8 rndis_host ipheth ucsi_glink typec_ucsi pmic_glink_altmode qcom_battmgr ccm aes_ce_ccm gcm ghash_ce \
  dm_mod dm_crypt xts aes_ce_blk ext4 btrfs xfs f2fs}"
PVE_ROOT="${PVE_ROOT:-${BUILDDIR}/pve-kernel-${PVE_KREL}}"
PVE_DTB_DIR="${PVE_DTB_DIR:-${BUILDDIR}/pve-dtbs-${PVE_LINUX_VERSION}}"

pve_kernel_image() { printf '%s' "${PVE_ROOT}/boot/vmlinuz-${PVE_KREL}"; }

pve_prepare_kernel() {
  local deb="${BUILDDIR}/downloads/${PVE_KERNEL_DEB}"
  [ -f "$(pve_kernel_image)" ] && return 0
  [ -n "${PVE_KERNEL_HASH}" ] || die "set PVE_KERNEL_HASH (sha256 of ${PVE_KERNEL_DEB})"
  download_checked "${PVE_KERNEL_URL}" "${deb}" "${PVE_KERNEL_HASH}"
  rm -rf "${PVE_ROOT}"
  mkdir -p "${PVE_ROOT}"
  dpkg-deb -x "${deb}" "${PVE_ROOT}"
  [ -f "$(pve_kernel_image)" ] || die "${PVE_KERNEL_DEB} has no boot/vmlinuz-${PVE_KREL}"
  [ -f "${PVE_ROOT}/lib/modules/${PVE_KREL}/modules.alias" ] || die "${PVE_KERNEL_DEB} has no modules.alias"
}

# The device trees, and each one's preprocessed source (for module selection).
pve_build_dtbs() {
  local tarball="${BUILDDIR}/downloads/linux-${PVE_LINUX_VERSION}.tar.xz" src dtc dt pre
  local stamp
  stamp="${PVE_DTB_DIR}/.stamp-$( { printf '%s' "${PVE_DTBS}"; cat "${TOPDIR}"/lab/dts-patches/*.patch 2>/dev/null; } | sha256sum | cut -c1-12)"
  if [ -n "${PVE_DTBS}" ] && [ -f "${stamp}" ]; then
    return 0
  fi
  download_checked "${PVE_LINUX_URL}" "${tarball}" "${PVE_LINUX_HASH}"
  src="${BUILDDIR}/linux-${PVE_LINUX_VERSION}-dts"
  rm -rf "${src}" "${PVE_DTB_DIR}"
  mkdir -p "${src}" "${PVE_DTB_DIR}"
  tar -C "${src}" --strip-components=1 -xJf "${tarball}" \
    "linux-${PVE_LINUX_VERSION}/arch/arm64/boot/dts" "linux-${PVE_LINUX_VERSION}/arch/arm/boot/dts" \
    "linux-${PVE_LINUX_VERSION}/include/dt-bindings" "linux-${PVE_LINUX_VERSION}/include/uapi" \
    "linux-${PVE_LINUX_VERSION}/scripts/dtc"
  # backports for device trees of this release (lab/dts-patches): applied
  # unless the release already has them
  local patch
  for patch in "${TOPDIR}"/lab/dts-patches/*.patch; do
    [ -f "${patch}" ] || continue
    if patch -d "${src}" -p1 -R --dry-run -s -f < "${patch}" >/dev/null 2>&1; then
      log "device tree backport already in ${PVE_LINUX_VERSION}: $(basename "${patch}")"
    else
      patch -d "${src}" -p1 -s -N < "${patch}" || die "device tree backport does not apply: ${patch}"
      log "device tree backport: $(basename "${patch}")"
    fi
  done
  # dtc from the same tree, for the host (a Debian binary needs Debian's glibc)
  dtc="${src}/scripts/dtc/dtc"
  (
    cd "${src}/scripts/dtc"
    flex -o dtc-lexer.lex.c dtc-lexer.l
    bison -d -o dtc-parser.tab.c dtc-parser.y
    gcc -O2 -DNO_YAML -I. -Ilibfdt -o dtc dtc.c flattree.c fstree.c data.c livetree.c treesource.c \
      srcpos.c checks.c util.c dtc-lexer.lex.c dtc-parser.tab.c libfdt/fdt*.c
  ) > "${BUILDDIR}/dtc-build.log" 2>&1 || die "building dtc failed, see ${BUILDDIR}/dtc-build.log"
  for dt in ${PVE_DTBS}; do
    pre="${PVE_DTB_DIR}/$(basename "${dt}").pre.dts"
    cpp -nostdinc -undef -D__DTS__ -x assembler-with-cpp -I "${src}/include" \
      -I "${src}/arch/arm64/boot/dts" -I "${src}/arch/arm64/boot/dts/$(dirname "${dt}")" \
      -I "${src}/scripts/dtc/include-prefixes" "${src}/arch/arm64/boot/dts/${dt}.dts" -o "${pre}"
    # fixed after 7.3: these laptops keep no RTC offset in an EFI variable
    sed -i '/qcom,uefi-rtc-info;/d' "${pre}"
    "${dtc}" -q -I dts -O dtb -o "${PVE_DTB_DIR}/$(basename "${dt}").dtb" "${pre}"
    log "device tree $(basename "${dt}").dtb"
  done
  rm -rf "${src}"
  touch "${stamp}"
}

# The modules into the overlay: flat, as kmodloader wants them, with the
# load list.
pve_install_modules() {
  local moddir="${PVE_ROOT}/lib/modules/${PVE_KREL}" dest="${FILES_DIR}/lib/modules/${PVE_KREL}"
  local list="${BUILDDIR}/pve-modules.list" pre f n
  pve_prepare_kernel
  pve_build_dtbs
  : > "${list}"
  for pre in "${PVE_DTB_DIR}"/*.pre.dts; do
    [ -f "${pre}" ] || continue
    python3 "${TOPDIR}/lab/dt-modules.py" "${moddir}" "${pre}" >> "${list}"
  done
  # shellcheck disable=SC2086
  python3 "${TOPDIR}/lab/dt-modules.py" "${moddir}" /dev/null ${PVE_BASE_MODULES} >> "${list}"
  mkdir -p "${dest}" "${FILES_DIR}/etc/modules.d"
  : > "${FILES_DIR}/etc/modules.d/30-pve-kernel"
  awk '!seen[$0]++' "${list}" | while read -r f; do
    n="$(basename "${f}")"; n="${n%%.ko*}"
    case "${f}" in
      *.ko.zst) zstd -dcq "${moddir}/${f}" > "${dest}/${n}.ko" ;;
      *.ko.xz) xz -dc "${moddir}/${f}" > "${dest}/${n}.ko" ;;
      *) install -m 0644 "${moddir}/${f}" "${dest}/${n}.ko" ;;
    esac
    printf '%s\n' "${n//-/_}" >> "${FILES_DIR}/etc/modules.d/30-pve-kernel"
  done
  if [ -n "${PVE_EXTRA_MODULES_DIR}" ]; then
    # out-of-tree modules replace same-named ones (tee.ko, qcomtee.ko) and come last
    for f in "${PVE_EXTRA_MODULES_DIR}"/*.ko; do
      [ -f "${f}" ] || die "no .ko in PVE_EXTRA_MODULES_DIR ${PVE_EXTRA_MODULES_DIR}"
      n="$(basename "${f}" .ko)"
      install -m 0644 "${f}" "${dest}/${n}.ko"
      grep -qx "${n//-/_}" "${FILES_DIR}/etc/modules.d/30-pve-kernel" \
        || printf '%s\n' "${n//-/_}" >> "${FILES_DIR}/etc/modules.d/30-pve-kernel"
    done
  fi
  log "$(wc -l < "${FILES_DIR}/etc/modules.d/30-pve-kernel") modules of ${PVE_KREL} ($(du -sh "${dest}" | cut -f1))"
}

# The rootfs keeps only this kernel's modules and load lists.
pve_prune_rootfs() {
  local rootdir="$1" d f
  for d in "${rootdir}"/lib/modules/*; do
    [ "$(basename "${d}")" = "${PVE_KREL}" ] || rm -rf "${d}"
  done
  for f in "${rootdir}"/etc/modules.d/* "${rootdir}"/etc/modules-boot.d/*; do
    [ -e "${f}" ] || [ -L "${f}" ] || continue      # modules-boot.d: symlinks into modules.d
    [ "$(basename "${f}")" = 30-pve-kernel ] || rm -f "${f}"
  done
}

# ukify 257 (Debian trixie): .dtbauto and .hwids, which the host's may lack.
pve_ukify() {
  local root="${BUILDDIR}/ukify-root" dt
  local -a extra=()
  [ -x "${root}/usr/bin/ukify" ] || debian_extract amd64 systemd-ukify "${root}"
  for dt in "${PVE_DTB_DIR}"/*.dtb; do
    [ -f "${dt}" ] && extra+=(--devicetree-auto "${dt}")
  done
  [ ${#extra[@]} -eq 0 ] || extra+=(--hwids "${PVE_HWIDS_DIR}")
  run python3 "${root}/usr/bin/ukify" "$@" "${extra[@]}"
}
