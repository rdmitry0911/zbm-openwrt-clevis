#!/usr/bin/env bash
set -Eeuo pipefail

TOPDIR="$(CDPATH= cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"

OPENWRT_VERSION="${OPENWRT_VERSION:-25.12.4}"

# Target architecture of the image: x86_64 (default) or aarch64 (OpenWrt armsr/armv8,
# UEFI arm64 machines: servers, QEMU virt, Apple silicon through U-Boot).
ZBM_ARCH="${ZBM_ARCH:-x86_64}"
case "${ZBM_ARCH}" in
  x86_64)
    OWRT_TARGET=x86/64 OWRT_TARGET_DASH=x86-64 OWRT_SUBTARGET_DIR=linux-x86_64
    OWRT_SDK_CONFIG='CONFIG_TARGET_x86=y
CONFIG_TARGET_x86_64=y
CONFIG_TARGET_x86_64_DEVICE_generic=y'
    KERNEL_ARCH_NAME=x86 EFI_ARCH=x64 EFI_STUB_NAME=linuxx64.efi.stub
    DONOR_LIBDIR=lib/x86_64-linux-gnu DONOR_LD=lib64/ld-linux-x86-64.so.2
    TPM_EXTRA_MODULE=tpm_crb
    INITRD_COMPRESS_DEFAULT=gzip
    ;;
  aarch64)
    OWRT_TARGET=armsr/armv8 OWRT_TARGET_DASH=armsr-armv8 OWRT_SUBTARGET_DIR=linux-armsr_armv8
    OWRT_SDK_CONFIG='CONFIG_TARGET_armsr=y
CONFIG_TARGET_armsr_armv8=y
CONFIG_TARGET_armsr_armv8_DEVICE_generic=y'
    KERNEL_ARCH_NAME=arm64 EFI_ARCH=aa64 EFI_STUB_NAME=linuxaa64.efi.stub
    DONOR_LIBDIR=lib/aarch64-linux-gnu DONOR_LD=lib/ld-linux-aarch64.so.1
    TPM_EXTRA_MODULE=
    # the armsr kernel has no CONFIG_RD_* decompressor at all ("Initramfs
    # unpacking failed: compression method gzip not configured")
    INITRD_COMPRESS_DEFAULT=none
    ;;
  *) printf 'unsupported ZBM_ARCH: %s\n' "${ZBM_ARCH}" >&2; exit 1 ;;
esac
# The boot environment's kernel: OpenWrt's (default) or, on aarch64, Proxmox
# VE's own (ZBM_KERNEL=pve, lab/pve-kernel.sh) for machines only a newer
# kernel drives (Snapdragon X2 laptops).
ZBM_KERNEL="${ZBM_KERNEL:-openwrt}"
case "${ZBM_KERNEL}" in
  openwrt) ;;
  pve)
    [ "${ZBM_ARCH}" = aarch64 ] || { printf 'ZBM_KERNEL=pve is for ZBM_ARCH=aarch64\n' >&2; exit 1; }
    INITRD_COMPRESS_DEFAULT=gzip    # the PVE kernel has the decompressors
    ;;
  *) printf 'unsupported ZBM_KERNEL: %s\n' "${ZBM_KERNEL}" >&2; exit 1 ;;
esac

OPENWRT_BASE_URL="${OPENWRT_BASE_URL:-https://downloads.openwrt.org/releases/${OPENWRT_VERSION}/targets/${OWRT_TARGET}}"
OPENWRT_IB_TARBALL="${OPENWRT_IB_TARBALL:-openwrt-imagebuilder-${OPENWRT_VERSION}-${OWRT_TARGET_DASH}.Linux-x86_64.tar.zst}"
OPENWRT_SDK_TARBALL="${OPENWRT_SDK_TARBALL:-openwrt-sdk-${OPENWRT_VERSION}-${OWRT_TARGET_DASH}_gcc-14.3.0_musl.Linux-x86_64.tar.zst}"

ZFSBOOTMENU_REF="${ZFSBOOTMENU_REF:-v3.1.0}"
ZFSBOOTMENU_REPO="${ZFSBOOTMENU_REPO:-https://github.com/zbm-dev/zfsbootmenu.git}"
ZFSBOOTMENU_DIR="${ZFSBOOTMENU_DIR:-}"

CLEVIS_REF="${CLEVIS_REF:-v23}"
CLEVIS_REPO="${CLEVIS_REPO:-https://github.com/latchset/clevis.git}"
CLEVIS_DIR="${CLEVIS_DIR:-}"

# the PVE kernel brings its zfs.ko (7.3.5-1: 2.4.4-pve1); userspace matches it
OPENZFS_REF="${OPENZFS_REF:-$([ "${ZBM_KERNEL}" = pve ] && echo zfs-2.4.4 || echo zfs-2.4.3)}"
OPENZFS_REPO="${OPENZFS_REPO:-https://github.com/openzfs/zfs.git}"
OPENZFS_DIR="${OPENZFS_DIR:-}"

DEFAULT_JOBS="$(nproc)"
if [ "${DEFAULT_JOBS}" -gt 6 ]; then
  DEFAULT_JOBS=6
fi
JOBS="${JOBS:-${DEFAULT_JOBS}}"

if [ "${ZBM_ARCH}" = x86_64 ]; then
  BUILDDIR="${BUILDDIR:-${TOPDIR}/dist/openwrt-imagebuilder-uki-build}"
else
  BUILDDIR="${BUILDDIR:-${TOPDIR}/dist/openwrt-imagebuilder-uki-build-${ZBM_ARCH}$([ "${ZBM_KERNEL}" = pve ] && echo -pve)}"
fi
SRCDIR="${SRCDIR:-${BUILDDIR}/src}"
OUTDIR="${OUTDIR:-${TOPDIR}/dist}"
if [ "${ZBM_KERNEL}" = pve ]; then
  . "${TOPDIR}/lab/pve-kernel.sh"
  UKI="${UKI:-${OUTDIR}/vmlinuz-openwrt-${OPENWRT_VERSION}-${OWRT_TARGET_DASH}-pve-${PVE_KREL}-zbm-clevis-imagebuilder.efi}"
fi
UKI="${UKI:-${OUTDIR}/vmlinuz-openwrt-${OPENWRT_VERSION}-${OWRT_TARGET_DASH}-generic-zbm-clevis-imagebuilder.efi}"
STUB="${STUB:-/usr/lib/systemd/boot/efi/${EFI_STUB_NAME}}"
WORLD_REF="${WORLD_REF:-${TOPDIR}/lab/openwrt-current-world.txt}"
OVERLAY_DIR="${OVERLAY_DIR:-${TOPDIR}/overlay}"
# LOCAL_OVERLAY_DIR: files of one site or machine laid over the image after
# the repository overlay (e.g. a regulatory database with its CRDA helper);
# they stay outside the repository
LOCAL_OVERLAY_DIR="${LOCAL_OVERLAY_DIR:-}"
if [ "${ZBM_ARCH}" = x86_64 ] && { [ -n "${HOST_TOOL_ROOTFS:-}" ] || [ -d /tmp/openwrt-zbm-rootfs ]; }; then
  HOST_TOOL_ROOTFS="${HOST_TOOL_ROOTFS:-/tmp/openwrt-zbm-rootfs}"
else
  # Debian ${ZBM_ARCH} rootfs with the glibc tools (see make_donor_rootfs)
  HOST_TOOL_ROOTFS="${HOST_TOOL_ROOTFS:-${BUILDDIR:-${TOPDIR}/dist/openwrt-imagebuilder-uki-build}/donor-${ZBM_ARCH}}"
fi
TPM_CRB_KO="${TPM_CRB_KO:-}"
KEXEC_TOOLS_PATCH_DIR="${KEXEC_TOOLS_PATCH_DIR:-${TOPDIR}/patches/kexec-tools}"
if [ "${ZBM_ARCH}" = x86_64 ]; then
  KEXEC_TOOLS_VERSION="${KEXEC_TOOLS_VERSION:-2.0.28}"
else
  # 2.0.31+ unpacks zstd EFI zboot kernels (Proxmox VE arm64, Debian arm64)
  KEXEC_TOOLS_VERSION="${KEXEC_TOOLS_VERSION:-2.0.32}"
  KEXEC_TOOLS_HASH="${KEXEC_TOOLS_HASH:-8f81422a5fd2362cf6cb001b511e535565ed0f32c2f4451fb5eb68fed6710a5d}"
fi
KEXEC_TOOLS_URL="${KEXEC_TOOLS_URL:-https://cdn.kernel.org/pub/linux/utils/kernel/kexec/kexec-tools-${KEXEC_TOOLS_VERSION}.tar.xz}"
KEXEC_TOOLS_HASH="${KEXEC_TOOLS_HASH:-d2f0ef872f39e2fe4b1b01feb62b0001383207239b9f8041f98a95564161d053}"
PATCHED_KEXEC="${PATCHED_KEXEC:-${BUILDDIR}/kexec-tools-${KEXEC_TOOLS_VERSION}-patched/install/usr/sbin/kexec}"
KEXEC_SYSROOT="${KEXEC_SYSROOT:-${BUILDDIR}/kexec-sysroot-${ZBM_ARCH}}"
ZBM_SETFONT_SRC="${ZBM_SETFONT_SRC:-${TOPDIR}/tools/zbm-setfont.c}"
ZBM_SETFONT="${ZBM_SETFONT:-${BUILDDIR}/zbm-setfont/setfont}"
EXTRA_IWLWIFI_FIRMWARE_NAME="${EXTRA_IWLWIFI_FIRMWARE_NAME:-iwlwifi-so-a0-gf-a0-89.ucode}"
EXTRA_IWLWIFI_FIRMWARE_URL="${EXTRA_IWLWIFI_FIRMWARE_URL:-https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/iwlwifi/${EXTRA_IWLWIFI_FIRMWARE_NAME}?h=20260221}"
EXTRA_IWLWIFI_FIRMWARE_HASH="${EXTRA_IWLWIFI_FIRMWARE_HASH:-a68167801e24ac5c03f594f23ca7c0c1b151c7cfbe97da45ee22206dc2d970bf}"
EXTRA_IWLWIFI_FIRMWARE="${EXTRA_IWLWIFI_FIRMWARE:-${BUILDDIR}/downloads/${EXTRA_IWLWIFI_FIRMWARE_NAME}}"
EXTRA_IWLWIFI_PNVM_NAME="${EXTRA_IWLWIFI_PNVM_NAME:-iwlwifi-so-a0-gf-a0.pnvm}"
EXTRA_IWLWIFI_PNVM_URL="${EXTRA_IWLWIFI_PNVM_URL:-https://git.kernel.org/pub/scm/linux/kernel/git/firmware/linux-firmware.git/plain/intel/iwlwifi/${EXTRA_IWLWIFI_PNVM_NAME}?h=20260221}"
EXTRA_IWLWIFI_PNVM_HASH="${EXTRA_IWLWIFI_PNVM_HASH:-e855e1e545e76a62b2314dfbcdaf36fe12ca5e798b7d00c5e9a1d4740732ff09}"
EXTRA_IWLWIFI_PNVM="${EXTRA_IWLWIFI_PNVM:-${BUILDDIR}/downloads/${EXTRA_IWLWIFI_PNVM_NAME}}"

IB_DIR="${IB_DIR:-${BUILDDIR}/imagebuilder}"
SDK_DIR="${SDK_DIR:-${BUILDDIR}/sdk}"
FILES_DIR="${FILES_DIR:-${BUILDDIR}/files}"
INITRD_COMPRESS="${INITRD_COMPRESS:-${INITRD_COMPRESS_DEFAULT}}"   # gzip | none
case "${INITRD_COMPRESS}" in
  gzip) INITRD_COMPRESS_CMD="gzip -9n" INITRD_SUFFIX=.cpio.gz ;;
  none) INITRD_COMPRESS_CMD=cat INITRD_SUFFIX=.cpio ;;
  *) printf 'unsupported INITRD_COMPRESS: %s\n' "${INITRD_COMPRESS}" >&2; exit 1 ;;
esac
INITRD="${INITRD:-${BUILDDIR}/openwrt-zbm-initramfs${INITRD_SUFFIX}}"

log() {
  printf '[build-openwrt-imagebuilder-uki] %s\n' "$*"
}

die() {
  printf '[build-openwrt-imagebuilder-uki] ERROR: %s\n' "$*" >&2
  exit 1
}

need() {
  command -v "$1" >/dev/null 2>&1 || die "missing required tool: $1"
}

run() {
  log "+ $*"
  "$@"
}

clone_ref() {
  local repo ref dir

  repo="${1}"
  ref="${2}"
  dir="${3}"

  if [ -d "${dir}/.git" ]; then
    log "using existing checkout: ${dir}"
    git -C "${dir}" fetch --tags --depth 1 origin "${ref}" >/dev/null 2>&1 || true
    git -C "${dir}" checkout -q "${ref}"
    return
  fi

  rm -rf "${dir}"
  mkdir -p "$(dirname "${dir}")"
  run git clone --depth 1 --branch "${ref}" "${repo}" "${dir}"
}

download() {
  local url out

  url="${1}"
  out="${2}"

  if [ -s "${out}" ]; then
    log "using cached download: ${out}"
    return
  fi

  mkdir -p "$(dirname "${out}")"
  run curl -fL --retry 3 -o "${out}.tmp" "${url}"
  mv "${out}.tmp" "${out}"
}

download_checked() {
  local url out want have

  url="${1}"
  out="${2}"
  want="${3}"

  download "${url}" "${out}"
  have="$(sha256sum "${out}" | awk '{print $1}')"
  [ "${have}" = "${want}" ] || die "download hash mismatch for ${out}: ${have}"
}

extract_single_dir_tarball() {
  local tarball dest top

  tarball="${1}"
  dest="${2}"

  if [ -d "${dest}" ]; then
    log "using existing extracted tree: ${dest}"
    return
  fi

  rm -rf "${dest}.tmp"
  mkdir -p "${dest}.tmp"
  run tar -I zstd -xf "${tarball}" -C "${dest}.tmp"
  top="$(find "${dest}.tmp" -mindepth 1 -maxdepth 1 -type d | head -n 1)"
  [ -n "${top}" ] || die "tarball did not contain a top-level directory: ${tarball}"
  mv "${top}" "${dest}"
  rm -rf "${dest}.tmp"
}

prepare_openwrt_tools() {
  local dl

  dl="${BUILDDIR}/downloads"
  download "${OPENWRT_BASE_URL}/${OPENWRT_IB_TARBALL}" "${dl}/${OPENWRT_IB_TARBALL}"
  download "${OPENWRT_BASE_URL}/${OPENWRT_SDK_TARBALL}" "${dl}/${OPENWRT_SDK_TARBALL}"
  extract_single_dir_tarball "${dl}/${OPENWRT_IB_TARBALL}" "${IB_DIR}"
  extract_single_dir_tarball "${dl}/${OPENWRT_SDK_TARBALL}" "${SDK_DIR}"
}

sdk_write_config() {
  log "writing SDK config for OpenZFS build dependencies"
  printf '%s\n' "${OWRT_SDK_CONFIG}" > "${SDK_DIR}/.config"
  cat >> "${SDK_DIR}/.config" <<'EOF'
CONFIG_DEVEL=y
CONFIG_PACKAGE_attr=y
CONFIG_PACKAGE_libaio=y
CONFIG_PACKAGE_libtirpc=y
CONFIG_PACKAGE_libatomic=y
CONFIG_PACKAGE_libblkid=y
CONFIG_PACKAGE_libuuid=y
CONFIG_PACKAGE_zlib=y
CONFIG_PACKAGE_libopenssl=y
# CONFIG_PACKAGE_libopenssl-afalg is not set
# CONFIG_PACKAGE_libopenssl-conf is not set
# CONFIG_PACKAGE_libopenssl-devcrypto is not set
# CONFIG_PACKAGE_libopenssl-legacy is not set
# CONFIG_PACKAGE_libopenssl-padlock is not set
# CONFIG_OPENSSL_ENGINE is not set
# CONFIG_OPENSSL_ENGINE_BUILTIN is not set
# CONFIG_OPENSSL_ENGINE_BUILTIN_AFALG is not set
# CONFIG_OPENSSL_ENGINE_BUILTIN_DEVCRYPTO is not set
# CONFIG_OPENSSL_ENGINE_BUILTIN_PADLOCK is not set
# CONFIG_PACKAGE_util-linux is not set
EOF
  run make -C "${SDK_DIR}" defconfig
}

prepare_sdk_staging() {
  local kbuild target toolchain

  if [ "${SDK_FORCE_REBUILD:-0}" != "1" ]; then
    kbuild="$(find_sdk_kernel_dir || true)"
    target="$(find_sdk_target_dir || true)"
    toolchain="$(find_sdk_toolchain_dir || true)"
    # a fresh SDK already has the kernel and an (empty) target staging dir:
    # also require the OpenZFS dependencies built into it
    if [ -n "${kbuild}" ] && [ -n "${target}" ] && [ -n "${toolchain}" ] && [ -r "${kbuild}/Module.symvers" ] &&
       [ -r "${target}/usr/include/zlib.h" ] && [ -r "${target}/usr/include/tirpc/rpc/rpc.h" ]; then
      log "using existing SDK staging/kernel build outputs"
      return 0
    fi
  fi

  log "updating SDK feeds"
  run "${SDK_DIR}/scripts/feeds" update base packages
  run "${SDK_DIR}/scripts/feeds" install libtirpc libaio attr zlib openssl util-linux
  sdk_write_config

  log "building SDK staging dependencies for OpenZFS"
  run make -C "${SDK_DIR}" -j"${JOBS}" \
    package/feeds/packages/libtirpc/compile \
    package/feeds/packages/libaio/compile \
    package/feeds/packages/attr/compile \
    package/feeds/base/zlib/compile \
    package/feeds/base/openssl/compile \
    package/feeds/base/util-linux/compile
}

find_sdk_target_dir() {
  find "${SDK_DIR}/staging_dir" -maxdepth 1 -type d -name 'target-'"${ZBM_ARCH}"'_*' | sort | tail -n 1
}

find_sdk_toolchain_dir() {
  find "${SDK_DIR}/staging_dir" -maxdepth 1 -type d -name 'toolchain-'"${ZBM_ARCH}"'_*' | sort | tail -n 1
}

find_sdk_kernel_dir() {
  find "${SDK_DIR}/build_dir" -path "*/${OWRT_SUBTARGET_DIR}/linux-*/Module.symvers" -type f -printf '%h\n' | sort -V | tail -n 1
}

sdk_cross_prefix() {
  local toolchain gcc

  toolchain="$(find_sdk_toolchain_dir)"
  [ -n "${toolchain}" ] || die "cannot locate SDK toolchain staging dir"
  gcc="$(find "${toolchain}/bin" -maxdepth 1 -type f -name '*-openwrt-linux-musl-gcc' | sort | head -n 1)"
  [ -n "${gcc}" ] || die "cannot locate SDK cross gcc"
  printf '%s' "${gcc%gcc}"
}

kernel_release() {
  local kbuild rel

  if [ "${ZBM_KERNEL}" = pve ]; then
    printf '%s' "${PVE_KREL}"
    return 0
  fi
  kbuild="$(find_sdk_kernel_dir)"
  [ -n "${kbuild}" ] || die "cannot locate SDK kernel build dir"
  if [ -r "${kbuild}/include/config/kernel.release" ]; then
    rel="$(cat "${kbuild}/include/config/kernel.release")"
  else
    rel="$(sed -n 's/^#define UTS_RELEASE "\(.*\)"/\1/p' "${kbuild}/include/generated/utsrelease.h")"
  fi
  [ -n "${rel}" ] || die "cannot determine kernel release"
  printf '%s' "${rel}"
}

find_tpm_crb_ko() {
  local ko

  if [ -n "${TPM_CRB_KO}" ]; then
    [ -f "${TPM_CRB_KO}" ] || die "TPM_CRB_KO does not exist: ${TPM_CRB_KO}"
    printf '%s' "${TPM_CRB_KO}"
    return 0
  fi

  ko="$(find "${TOPDIR}/dist/openwrt-release-build/src/openwrt-${OPENWRT_VERSION}" \
      -path '*/linux-x86_64/linux-*/drivers/char/tpm/tpm_crb.ko' \
      -type f 2>/dev/null | sort -V | tail -n 1)"
  [ -n "${ko}" ] || return 1
  printf '%s' "${ko}"
}

install_extra_kernel_modules() {
  local krel ko dest

  if [ -z "${TPM_EXTRA_MODULE}" ]; then
    log "no extra TPM module for ${ZBM_ARCH} (kmod-tpm-tis comes from the package feed)"
    return 0
  fi

  krel="$(kernel_release)"
  if ! ko="$(find_tpm_crb_ko)"; then
    die "missing tpm_crb.ko; build it with CONFIG_TCG_CRB=m or set TPM_CRB_KO=/path/to/tpm_crb.ko"
  fi

  dest="${FILES_DIR}/lib/modules/${krel}"
  mkdir -p "${dest}"
  log "installing extra kernel module tpm_crb.ko from ${ko}"
  install -m 0644 "${ko}" "${dest}/tpm_crb.ko"
  install -m 0644 "${ko}" "${dest}/tpm_crb.good.ko"
}

build_patched_kexec() {
  local tarball builddir install_dir patch_file hash

  if [ "${KEXEC_TOOLS_FORCE_REBUILD:-0}" != "1" ] && [ -x "${PATCHED_KEXEC}" ]; then
    log "using existing patched kexec: ${PATCHED_KEXEC}"
    return 0
  fi

  [ -d "${KEXEC_TOOLS_PATCH_DIR}" ] || die "missing kexec-tools patch directory: ${KEXEC_TOOLS_PATCH_DIR}"

  tarball="${BUILDDIR}/downloads/kexec-tools-${KEXEC_TOOLS_VERSION}.tar.xz"
  builddir="${BUILDDIR}/kexec-tools-${KEXEC_TOOLS_VERSION}-patched/src"
  install_dir="${BUILDDIR}/kexec-tools-${KEXEC_TOOLS_VERSION}-patched/install"

  download "${KEXEC_TOOLS_URL}" "${tarball}"
  hash="$(sha256sum "${tarball}" | awk '{print $1}')"
  [ "${hash}" = "${KEXEC_TOOLS_HASH}" ] || die "kexec-tools tarball hash mismatch: ${hash}"

  rm -rf "${builddir}" "${install_dir}"
  mkdir -p "${builddir}" "${install_dir}"
  run tar -xf "${tarball}" -C "${builddir}" --strip-components=1

  for patch_file in "${KEXEC_TOOLS_PATCH_DIR}"/*.patch; do
    [ -f "${patch_file}" ] || continue
    if [ "${ZBM_ARCH}" != x86_64 ]; then
      log "skipping x86 kexec-tools patch for ${ZBM_ARCH}: ${patch_file}"
      continue
    fi
    log "applying kexec-tools patch: ${patch_file}"
    ( cd "${builddir}" && patch -p1 < "${patch_file}" )
  done

  if [ "${ZBM_ARCH}" != x86_64 ] && [ ! -e "${KEXEC_SYSROOT}/zlib/libzstd.a" ]; then
    # zlib headers and libz.a of the target architecture for the cross build
    log "creating ${ZBM_ARCH} zlib sysroot for kexec-tools"
    rm -rf "${KEXEC_SYSROOT}"
    debian_extract "$([ "${ZBM_ARCH}" = aarch64 ] && echo arm64 || echo "${ZBM_ARCH}")" zlib1g-dev,libzstd-dev "${KEXEC_SYSROOT}"
    # only zlib and zstd (static): the cross toolchain keeps its own libc
    mkdir -p "${KEXEC_SYSROOT}/zlib/include"
    cp "${KEXEC_SYSROOT}/usr/include/zlib.h" "${KEXEC_SYSROOT}/usr/include/zstd.h" "${KEXEC_SYSROOT}/usr/include/zstd_errors.h" \
      "${KEXEC_SYSROOT}/zlib/include/"
    cp "${KEXEC_SYSROOT}/usr/include/zconf.h" "${KEXEC_SYSROOT}/zlib/include/" 2>/dev/null \
      || cp "${KEXEC_SYSROOT}/usr/include/${ZBM_ARCH}-linux-gnu/zconf.h" "${KEXEC_SYSROOT}/zlib/include/"
    cp "${KEXEC_SYSROOT}/usr/lib/${ZBM_ARCH}-linux-gnu/libz.a" "${KEXEC_SYSROOT}/usr/lib/${ZBM_ARCH}-linux-gnu/libzstd.a" \
      "${KEXEC_SYSROOT}/zlib/"
  fi
  log "building patched kexec-tools ${KEXEC_TOOLS_VERSION}"
  (
    set -Eeuo pipefail
    cd "${builddir}"
    if [ "${ZBM_ARCH}" = x86_64 ]; then
      ./configure \
        --prefix=/usr \
        --sbindir=/usr/sbin \
        --without-zlib \
        --without-lzma
    else
      # glibc build like the x86 one (it runs on the donor's libraries); zlib
      # linked in statically: arm64 kernels come as Image.gz / EFI zboot.
      ./configure \
        --host="${ZBM_ARCH}-linux-gnu" \
        --prefix=/usr \
        --sbindir=/usr/sbin \
        --with-zlib \
        --with-zstd \
        --without-lzma \
        CC="${ZBM_ARCH}-linux-gnu-gcc" \
        CPPFLAGS="-I${KEXEC_SYSROOT}/zlib/include" \
        LDFLAGS="-L${KEXEC_SYSROOT}/zlib"
    fi
    make -j"${JOBS}"
    make DESTDIR="${install_dir}" install
  )

  [ -x "${PATCHED_KEXEC}" ] || die "patched kexec build did not produce ${PATCHED_KEXEC}"
  if [ "${ZBM_ARCH}" = x86_64 ]; then strip --strip-unneeded "${PATCHED_KEXEC}"; else "${ZBM_ARCH}-linux-gnu-strip" --strip-unneeded "${PATCHED_KEXEC}"; fi
}

install_patched_kexec() {
  [ -x "${PATCHED_KEXEC}" ] || die "missing patched kexec binary: ${PATCHED_KEXEC}"

  log "installing patched kexec from ${PATCHED_KEXEC}"
  install -d "${FILES_DIR}/usr/sbin" "${FILES_DIR}/sbin"
  install -m 0755 "${PATCHED_KEXEC}" "${FILES_DIR}/usr/sbin/kexec"
  ln -snf ../usr/sbin/kexec "${FILES_DIR}/sbin/kexec"
}

build_zbm_setfont() {
  local cross

  [ -f "${ZBM_SETFONT_SRC}" ] || die "missing setfont source: ${ZBM_SETFONT_SRC}"

  if [ "${ZBM_SETFONT_FORCE_REBUILD:-0}" != "1" ] &&
     [ -x "${ZBM_SETFONT}" ] &&
     [ "${ZBM_SETFONT}" -nt "${ZBM_SETFONT_SRC}" ]; then
    log "using existing setfont helper: ${ZBM_SETFONT}"
    return 0
  fi

  cross="$(sdk_cross_prefix)"
  mkdir -p "$(dirname "${ZBM_SETFONT}")"
  log "building setfont helper"
  run env STAGING_DIR="${SDK_DIR}/staging_dir" \
    "${cross}gcc" -Os -Wall -Wextra -std=c99 -o "${ZBM_SETFONT}" "${ZBM_SETFONT_SRC}"
  "${cross}strip" --strip-unneeded "${ZBM_SETFONT}" || true
}

install_zbm_setfont() {
  build_zbm_setfont
  install -d "${FILES_DIR}/usr/bin"
  install -m 0755 "${ZBM_SETFONT}" "${FILES_DIR}/usr/bin/setfont"
}

install_extra_iwlwifi_firmware() {
  [ "${INSTALL_EXTRA_IWLWIFI_FIRMWARE:-1}" = "1" ] || return 0

  download_checked \
    "${EXTRA_IWLWIFI_FIRMWARE_URL}" \
    "${EXTRA_IWLWIFI_FIRMWARE}" \
    "${EXTRA_IWLWIFI_FIRMWARE_HASH}"
  download_checked \
    "${EXTRA_IWLWIFI_PNVM_URL}" \
    "${EXTRA_IWLWIFI_PNVM}" \
    "${EXTRA_IWLWIFI_PNVM_HASH}"

  log "installing extra iwlwifi firmware ${EXTRA_IWLWIFI_FIRMWARE_NAME} ${EXTRA_IWLWIFI_PNVM_NAME}"
  install -d "${FILES_DIR}/lib/firmware"
  install -m 0644 "${EXTRA_IWLWIFI_FIRMWARE}" \
    "${FILES_DIR}/lib/firmware/${EXTRA_IWLWIFI_FIRMWARE_NAME}"
  install -m 0644 "${EXTRA_IWLWIFI_PNVM}" \
    "${FILES_DIR}/lib/firmware/${EXTRA_IWLWIFI_PNVM_NAME}"
}

module_this_module_size() {
  readelf -S --wide "$1" | awk '
    $0 ~ /\.gnu\.linkonce\.this_module/ {
      for (i = 1; i <= NF; i++) {
        if ($i == ".gnu.linkonce.this_module") {
          print $(i + 4)
          found = 1
          exit
        }
      }
    }
    END { if (!found) exit 1 }
  '
}

install_cached_openzfs() {
  local install_root

  install_root="${1}"
  rsync -a "${install_root}/" "${FILES_DIR}/"
}

build_openzfs() {
  local src builddir kbuild target toolchain cross build_triplet krel install_root tmp_install

  if [ -n "${OPENZFS_DIR}" ]; then
    src="${OPENZFS_DIR}"
    [ -d "${src}" ] || die "OPENZFS_DIR does not exist: ${src}"
  else
    src="${SRCDIR}/zfs-${OPENZFS_REF}"
    clone_ref "${OPENZFS_REPO}" "${OPENZFS_REF}" "${src}"
  fi

  builddir="${src}"
  kbuild="$(find_sdk_kernel_dir)"
  target="$(find_sdk_target_dir)"
  toolchain="$(find_sdk_toolchain_dir)"
  cross="$(sdk_cross_prefix)"
  build_triplet="$(gcc -dumpmachine)"
  krel="$(kernel_release)"
  install_root="${OPENZFS_INSTALL_ROOT:-${BUILDDIR}/openzfs-${OPENZFS_REF}-${krel}/install}"

  [ -n "${kbuild}" ] || die "cannot locate SDK kernel build dir"
  [ -n "${target}" ] || die "cannot locate SDK target staging dir"
  [ -n "${toolchain}" ] || die "cannot locate SDK toolchain staging dir"
  [ -r "${kbuild}/Module.symvers" ] || die "SDK kernel lacks Module.symvers"
  local zfs_config=all
  [ "${ZBM_KERNEL}" != pve ] || zfs_config=user   # zfs.ko comes with the PVE kernel

  if [ "${OPENZFS_FORCE_REBUILD:-0}" != "1" ] &&
     [ -x "${install_root}/usr/sbin/zfs" ] &&
     { [ "${zfs_config}" = user ] || [ -e "${install_root}/lib/modules/${krel}/zfs.ko" ]; }; then
    log "using cached OpenZFS install tree: ${install_root}"
    install_cached_openzfs "${install_root}"
    return 0
  fi

  if [ -f "${builddir}/Makefile" ] && [ "${OPENZFS_FORCE_REBUILD:-0}" = "1" ]; then
    log "cleaning previous in-tree OpenZFS build artifacts"
    ( cd "${builddir}" && make distclean || make clean || true )
  fi

  tmp_install="${install_root}.tmp"
  rm -rf "${tmp_install}"
  mkdir -p "${tmp_install}"

  log "building OpenZFS ${OPENZFS_REF} for SDK kernel ${krel}"
  ( cd "${src}" && [ -x ./configure ] || ./autogen.sh )
  (
    set -Eeuo pipefail
    export STAGING_DIR="${SDK_DIR}/staging_dir"
    # OpenZFS asks curl-config for libcurl (keylocation=https): the host's
    # answer is wrong for the target, and ZBM loads keys from files
    mkdir -p "${BUILDDIR}/no-host-config"
    printf '#!/bin/sh\nexit 1\n' > "${BUILDDIR}/no-host-config/curl-config"
    chmod 755 "${BUILDDIR}/no-host-config/curl-config"
    export PATH="${BUILDDIR}/no-host-config:${toolchain}/bin:${PATH}"
    export PKG_CONFIG_LIBDIR="${target}/usr/lib/pkgconfig:${target}/usr/share/pkgconfig"
    export PKG_CONFIG_PATH="${PKG_CONFIG_LIBDIR}"
    export CPPFLAGS="-I${target}/usr/include -I${target}/usr/include/tirpc"
    export CFLAGS="-Os -pipe -I${target}/usr/include -I${target}/usr/include/tirpc"
    export LDFLAGS="-L${target}/usr/lib -Wl,-rpath-link,${target}/usr/lib -Wl,-rpath-link,${builddir}/.libs"
    export KERNEL_CC="${cross}gcc"
    export KERNEL_LD="${cross}ld"
    export KERNEL_CROSS_COMPILE="${cross}"
    export KERNEL_ARCH="${KERNEL_ARCH_NAME}"
    cd "${builddir}"
    if [ ! -f Makefile ]; then
      "${src}/configure" \
        --build="${build_triplet}" \
        --host="${ZBM_ARCH}-openwrt-linux-musl" \
        --prefix=/usr \
        --sbindir=/usr/sbin \
        --libdir=/usr/lib \
        --with-config="${zfs_config}" \
        --with-linux="${kbuild}" \
        --with-linux-obj="${kbuild}" \
        --disable-nls \
        --disable-pyzfs \
        --without-python \
        --without-dracutdir \
        --without-systemdunitdir \
        --without-systemdpresetdir \
        CC="${cross}gcc" \
        LD="${cross}ld" \
        AR="${cross}ar" \
        NM="${cross}nm" \
        OBJCOPY="${cross}objcopy" \
        RANLIB="${cross}ranlib" \
        STRIP="${cross}strip"
    else
      log "using existing OpenZFS configure output; set OPENZFS_FORCE_REBUILD=1 to force distclean"
    fi
    make -j"${JOBS}"
    make DESTDIR="${tmp_install}" install
  )

  rm -rf \
    "${tmp_install}/usr/include" \
    "${tmp_install}/usr/lib/pkgconfig" \
    "${tmp_install}/usr/share/doc" \
    "${tmp_install}/usr/share/man" \
    "${tmp_install}/usr/share/zfs/zfs-tests" \
    "${tmp_install}/usr/src" \
    "${tmp_install}no"

  mkdir -p "${tmp_install}/lib/modules/${krel}"
  for module in spl.ko zfs.ko; do
    local src rel dest

    src="$(find "${tmp_install}/lib/modules/${krel}" -mindepth 2 -type f -name "${module}" | sort | head -n 1)"
    [ -n "${src}" ] || continue
    rel="${src#"${tmp_install}/lib/modules/${krel}/"}"
    dest="${tmp_install}/lib/modules/${krel}/${module}"
    rm -f "${dest}"
    ln -snf "${rel}" "${dest}"
  done

  rm -rf "${install_root}"
  mkdir -p "$(dirname "${install_root}")"
  mv "${tmp_install}" "${install_root}"
  install_cached_openzfs "${install_root}"
}

install_zfsbootmenu() {
  local src

  if [ -n "${ZFSBOOTMENU_DIR}" ]; then
    src="${ZFSBOOTMENU_DIR}"
    [ -d "${src}/zfsbootmenu" ] || die "ZFSBOOTMENU_DIR lacks zfsbootmenu tree: ${src}"
  else
    src="${SRCDIR}/zfsbootmenu-${ZFSBOOTMENU_REF}"
    clone_ref "${ZFSBOOTMENU_REPO}" "${ZFSBOOTMENU_REF}" "${src}"
  fi

  log "installing ZFSBootMenu runtime from ${src}"
  run "${src}/install-tree.sh" "${src}/zfsbootmenu" "${FILES_DIR}"

  mkdir -p \
    "${FILES_DIR}/etc" \
    "${FILES_DIR}/lib" \
    "${FILES_DIR}/libexec/init.d" \
    "${FILES_DIR}/libexec/hooks" \
    "${FILES_DIR}/usr/share/docs/help-files" \
    "${FILES_DIR}/usr/share/zfsbootmenu/fonts"
  printf 'return 0\n' > "${FILES_DIR}/lib/profiling-lib.sh"
  chmod 0644 "${FILES_DIR}/lib/profiling-lib.sh"
  rsync -a "${src}/zfsbootmenu/init.d/" "${FILES_DIR}/libexec/init.d/"
  rsync -a "${src}/zfsbootmenu/hooks/" "${FILES_DIR}/libexec/hooks/"
  rsync -a "${src}/zfsbootmenu/help-files/" "${FILES_DIR}/usr/share/docs/help-files/"
  rsync -a "${src}/zfsbootmenu/fonts/" "${FILES_DIR}/usr/share/zfsbootmenu/fonts/"
  if [ -r "${src}/zfsbootmenu/zbm-release" ]; then
    install -m 0644 "${src}/zfsbootmenu/zbm-release" "${FILES_DIR}/etc/zbm-release"
  fi
}

install_clevis_scripts() {
  local src f

  if [ -n "${CLEVIS_DIR}" ]; then
    src="${CLEVIS_DIR}"
    [ -d "${src}/src" ] || die "CLEVIS_DIR lacks src tree: ${src}"
  else
    src="${SRCDIR}/clevis-${CLEVIS_REF}"
    clone_ref "${CLEVIS_REPO}" "${CLEVIS_REF}" "${src}"
  fi

  mkdir -p "${FILES_DIR}/usr/bin"

  log "installing Clevis shell runtime from ${src}"
  for f in \
    src/clevis \
    src/clevis-decrypt \
    src/pins/tpm2/clevis-decrypt-tpm2 \
    src/pins/tpm2/clevis-encrypt-tpm2 \
    src/pins/sss/clevis-decrypt-null \
    src/pins/sss/clevis-encrypt-null \
    src/pins/tang/clevis-decrypt-tang \
    src/pins/tang/clevis-encrypt-tang \
    src/pins/file/clevis-decrypt-file \
    src/pins/file/clevis-encrypt-file; do
    [ -f "${src}/${f}" ] || continue
    install -m 0755 "${src}/${f}" "${FILES_DIR}/usr/bin/${f##*/}"
  done
}

copy_donor_path() {
  local path src dst

  path="${1}"
  src="${HOST_TOOL_ROOTFS}${path}"
  [ -e "${src}" ] || return 0
  dst="${FILES_DIR}${path}"
  mkdir -p "$(dirname "${dst}")"
  cp -a "${src}" "${dst}"
}

debian_extract() {
  # debian_extract DEBARCH PKG[,PKG...] DIR: unpack Debian packages with their
  # dependencies into DIR, unprivileged: apt resolves and downloads into a
  # private tree, dpkg-deb unpacks (no maintainer scripts, no emulation).
  local debarch="$1" pkgs="$2" dir="$3" work kr suite
  local -a A

  need apt-get
  need dpkg-deb
  suite="${DONOR_SUITE:-trixie}"
  kr="${DEBIAN_KEYRING:-/usr/share/keyrings/debian-archive-keyring.gpg}"
  [ -r "${kr}" ] || die "missing Debian archive keyring ${kr} (set DEBIAN_KEYRING)"
  work="${BUILDDIR}/apt-${debarch}"
  rm -rf "${work}" "${dir}"
  mkdir -p "${work}"/{etc/apt/preferences.d,etc/apt/sources.list.d,var/lib/apt/lists/partial,var/cache/apt/archives/partial,var/lib/dpkg} "${dir}"
  : > "${work}/var/lib/dpkg/status"
  cat > "${work}/etc/apt/sources.list" <<EOF
deb [signed-by=${kr}] http://deb.debian.org/debian ${suite} main
deb [signed-by=${kr}] http://deb.debian.org/debian ${suite}-updates main
deb [signed-by=${kr}] http://security.debian.org/debian-security ${suite}-security main
EOF
  A=(-o Dir="${work}" -o Dir::State::status="${work}/var/lib/dpkg/status" -o Debug::NoLocking=1
     -o APT::Architecture="${debarch}" -o APT::Architectures::="${debarch}" -o Acquire::Languages=none
     -o APT::Install-Recommends=false -o Dir::Etc::trusted=/dev/null -o Dir::Etc::trustedparts=/nonexistent)
  run apt-get "${A[@]}" update -qq
  # shellcheck disable=SC2046
  run apt-get "${A[@]}" install -y -qq --download-only $(printf '%s' "${pkgs}" | tr ',' ' ')
  for deb in "${work}"/var/cache/apt/archives/*.deb; do
    dpkg-deb -x "${deb}" "${dir}"
  done
}

make_donor_rootfs() {
  # The glibc tools Clevis/ZBM use (tpm2-tools, fzf, ...) with their libraries,
  # from Debian packages of the target architecture. "extract" runs no
  # maintainer scripts, so no emulation of the target CPU is needed.
  local debarch suite

  [ ! -d "${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}" ] || return 0
  case "${ZBM_ARCH}" in aarch64) debarch=arm64 ;; x86_64) debarch=amd64 ;; *) debarch="${ZBM_ARCH}" ;; esac
  suite="${DONOR_SUITE:-trixie}"
  log "creating ${debarch} donor rootfs (Debian ${suite}) in ${HOST_TOOL_ROOTFS}"
  debian_extract "${debarch}" libc6,tpm2-tools,fzf,mawk,coreutils,hostname,less "${HOST_TOOL_ROOTFS}"
  # usrmerge layout: lib -> usr/lib
  if [ ! -e "${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}" ] && [ -d "${HOST_TOOL_ROOTFS}/usr/${DONOR_LIBDIR}" ]; then
    ln -s usr/lib "${HOST_TOOL_ROOTFS}/lib"
  fi
}

install_donor_glibc_tools() {
  local tool fallback_root ld_src

  make_donor_rootfs

  if [ ! -d "${HOST_TOOL_ROOTFS}" ]; then
    fallback_root="$(find_ib_rootfs_dir || true)"
    if [ -n "${fallback_root}" ] && [ -d "${fallback_root}/${DONOR_LIBDIR}" ]; then
      log "HOST_TOOL_ROOTFS is missing; using previous ImageBuilder rootfs donor: ${fallback_root}"
      HOST_TOOL_ROOTFS="${fallback_root}"
    else
      die "missing HOST_TOOL_ROOTFS donor: ${HOST_TOOL_ROOTFS}"
    fi
  fi

  log "installing donor glibc tools required by Clevis/ZBM from ${HOST_TOOL_ROOTFS}"
  for tool in tpm2 fzf mawk head tail sort hostname nohup less; do
    copy_donor_path "/usr/bin/${tool}"
  done

  if [ -x "${FILES_DIR}/usr/bin/tpm2" ]; then
    find "${HOST_TOOL_ROOTFS}/usr/bin" -maxdepth 1 \( -type f -o -type l \) -name 'tpm2_*' -printf '%f\n' \
      | while read -r tool; do
          ln -snf tpm2 "${FILES_DIR}/usr/bin/${tool}"
        done
  fi

  if [ -d "${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}" ]; then
    mkdir -p "${FILES_DIR}/lib"
    rm -rf "${FILES_DIR:?}/${DONOR_LIBDIR}"
    cp -aL "${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}" "${FILES_DIR}/lib/" 2>/dev/null \
      || cp -a "${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}" "${FILES_DIR}/lib/"
  fi
  # The tools' ELF interpreter. A usr-merged Debian donor has no lib64/ (the
  # x86-64 loader is in usr/lib64), so take the real file from the multiarch
  # directory; without it every donor tool is "not found" and preinit hangs.
  ld_src="${HOST_TOOL_ROOTFS}/${DONOR_LD}"
  [ -e "${ld_src}" ] || ld_src="${HOST_TOOL_ROOTFS}/${DONOR_LIBDIR}/$(basename "${DONOR_LD}")"
  [ -e "${ld_src}" ] || die "glibc loader ${DONOR_LD} not found in donor ${HOST_TOOL_ROOTFS}"
  mkdir -p "${FILES_DIR}/$(dirname "${DONOR_LD}")"
  cp -aL "${ld_src}" "${FILES_DIR}/${DONOR_LD}"
}

install_repo_overlay() {
  [ -d "${OVERLAY_DIR}" ] || die "missing overlay directory: ${OVERLAY_DIR}"

  log "copying repository runtime overlay"
  rsync -a "${OVERLAY_DIR}/" "${FILES_DIR}/"

  mkdir -p "${FILES_DIR}/libexec/load_key.d" "${FILES_DIR}/etc/rc.d"
  install -m 0755 "${TOPDIR}/hooks/load_key_zfs_clevis_hook.sh" \
    "${FILES_DIR}/libexec/load_key.d/10-clevis-tpm2"
  ln -snf ../init.d/zbm-kcl-setup "${FILES_DIR}/etc/rc.d/S19zbm-kcl-setup"

  if [ -n "${LOCAL_OVERLAY_DIR}" ]; then
    [ -d "${LOCAL_OVERLAY_DIR}" ] || die "missing local overlay directory: ${LOCAL_OVERLAY_DIR}"
    log "copying local overlay ${LOCAL_OVERLAY_DIR}"
    rsync -a "${LOCAL_OVERLAY_DIR}/" "${FILES_DIR}/"
  fi
}

prepare_files_overlay() {
  rm -rf "${FILES_DIR}"
  mkdir -p "${FILES_DIR}"

  install_zfsbootmenu
  install_clevis_scripts
  install_donor_glibc_tools
  install_repo_overlay
  install_extra_iwlwifi_firmware
  install_extra_kernel_modules
  [ "${ZBM_KERNEL}" != pve ] || pve_install_modules
  install_patched_kexec
  install_zbm_setfont
  # git's semantics (644/755), whatever the checkout's umask/ACL made of it
  chmod -R u+rwX,go+rX,go-w "${FILES_DIR}"
}

sanitize_package_name() {
  sed 's/=.*//' | sed '/^$/d'
}

imagebuilder_packages() {
  {
    sanitize_package_name < "${WORLD_REF}" \
      | grep -Ev '^(base-files|kernel|libc|fzf|mawk|tpm2|tpm2-tools|kmod-tpm-crb|mwan3)$' \
      | grep -Ev '^(i915-firmware-dmc|kmod-acpi-video|kmod-backlight|kmod-dma-buf|kmod-drm.*)$' \
      | grep -Ev '(amdgpu|i915|nouveau|nvidia)'
    printf '%s\n' \
      apk-mbedtls \
      bash \
      bind-dig \
      blkid \
      btrfs-progs \
      conntrack \
      cryptsetup \
      ethtool \
      ip-full \
      iperf3 \
      iputils-arping \
      iputils-ping \
      iputils-tracepath \
      jose \
      jq \
      kmod-dm \
      kmod-fs-btrfs \
      kmod-fs-f2fs \
      kmod-fs-xfs \
      libatomic \
      libtirpc \
      lvm2 \
      mtr-nojson \
      netcat \
      pciutils \
      socat \
      ss \
      tcpdump \
      usbutils \
      -i915-firmware-dmc \
      -kmod-acpi-video \
      -kmod-backlight \
      -kmod-dma-buf \
      -kmod-drm \
      -kmod-drm-buddy \
      -kmod-drm-display-helper \
      -kmod-drm-exec \
      -kmod-drm-i915 \
      -kmod-drm-kms-helper \
      -kmod-drm-suballoc-helper \
      -kmod-drm-ttm \
      -kmod-drm-ttm-helper
  } | sort -u | tr '\n' ' '
}

ib_available_packages() {
  # Names of the packages the Image Builder's feeds offer for this target.
  local mk apk

  mk="${BUILDDIR}/print-apk.mk"
  printf 'print-apk:\n\t@echo $(APK) --arch $(ARCH_PACKAGES)\n' > "${mk}"
  apk="$(STAGING_DIR_HOST="${IB_DIR}/staging_dir/host" make -s -C "${IB_DIR}" -f Makefile -f "${mk}" print-apk | tail -n 1)"
  # run apk itself (without the fakeroot wrapper in front of it)
  apk="${IB_DIR}/staging_dir/host/bin/apk${apk#*/staging_dir/host/bin/apk}"
  # shellcheck disable=SC2086
  ${apk} list --available 2>/dev/null | awk '{n = $1; sub(/-[0-9][^-]*(-r[0-9]+)?$/, "", n); print n}' | sort -u
}

filter_target_packages() {
  # Keep what this target's feeds have (the reference list comes from an x86
  # system; optional extras may be missing on a target).
  local avail pkg name kept dropped

  run env STAGING_DIR_HOST="${IB_DIR}/staging_dir/host" make -s -C "${IB_DIR}" USER_PROFILE=generic package_reload >&2
  avail="${BUILDDIR}/available-packages.txt"
  ib_available_packages > "${avail}"
  [ -s "${avail}" ] || die "cannot list the Image Builder's packages"
  kept=() dropped=()
  for pkg in $1; do
    name="${pkg#-}"
    if grep -qxF "${name}" "${avail}"; then kept+=("${pkg}")
    elif grep -qxF "${name}1" "${avail}"; then kept+=("${pkg%"${name}"}${name}1")   # libatomic -> libatomic1
    else dropped+=("${pkg}"); fi
  done
  log "not available for ${ZBM_ARCH}, left out: ${dropped[*]:-none}" >&2
  printf '%s ' "${kept[@]}"
}

build_imagebuilder_rootfs() {
  local packages rootfs_partsize

  [ -f "${WORLD_REF}" ] || die "missing package reference list: ${WORLD_REF}"
  packages="$(imagebuilder_packages)"
  if [ "${ZBM_ARCH}" != x86_64 ]; then
    # TPM over MMIO/SPI (arm64 boards, QEMU virt) and common arm64 NICs/disks
    packages="${packages} kmod-tpm kmod-tpm-tis kmod-tpm-tis-spi kmod-nvme kmod-e1000e kmod-igb kmod-ixgbe kmod-i40e kmod-tg3 kmod-r8169 kmod-virtio-net"
  fi
  # Laptop Wi-Fi beyond Intel: on a machine whose only uplink is Wi-Fi the boot
  # environment must get online itself (ssh unlock, notifications)
  packages="${packages} ${ZBM_WIFI_PACKAGES:-kmod-mt7921e kmod-mt7921-firmware kmod-mt7922-firmware \
    kmod-mt7925e kmod-mt7925-firmware kmod-rtw89-8851be kmod-rtw89-8852be kmod-rtw89-8852ce kmod-rtw89-8922ae \
    kmod-rtw88-8821ce kmod-rtw88-8822be kmod-rtw88-8822ce kmod-ath11k-pci ath11k-firmware-wcn6855 \
    ath11k-firmware-qca2066 ath11k-firmware-qca6390 kmod-ath12k ath12k-firmware-wcn7850 kmod-brcmfmac}"
  rootfs_partsize="${ROOTFS_PARTSIZE:-512}"

  if [ "${IMAGEBUILDER_FULL_IMAGE:-0}" = "1" ]; then
    log "building Image Builder full image set"
    run make -C "${IB_DIR}" image PROFILE=generic ROOTFS_PARTSIZE="${rootfs_partsize}" PACKAGES="${packages}" FILES="${FILES_DIR}"
    return 0
  fi

  log "building Image Builder rootfs only"
  find "${IB_DIR}/build_dir" -maxdepth 2 -type d -name 'root-*' -prune -exec rm -rf {} +
  # what "make image" creates before package_reload (a fresh Image Builder has none of it)
  local tdir
  tdir="$(find "${IB_DIR}/build_dir" -maxdepth 1 -type d -name 'target-*' | sort | tail -n 1)"
  [ -n "${tdir}" ] || die "cannot locate Image Builder target build dir"
  mkdir -p "${IB_DIR}/dl" "${IB_DIR}/tmp" "${IB_DIR}/bin" "${tdir}/root-${OWRT_TARGET%%/*}"
  packages="$(filter_target_packages "${packages}")"
  run env STAGING_DIR_HOST="${IB_DIR}/staging_dir/host" make -C "${IB_DIR}" \
    USER_PROFILE=generic \
    USER_PACKAGES="${packages}" \
    USER_FILES="${FILES_DIR}" \
    CONFIG_TARGET_ROOTFS_PARTSIZE="${rootfs_partsize}" \
    package_reload package_install prepare_rootfs
}

find_ib_rootfs_dir() {
  find "${IB_DIR}/build_dir" -maxdepth 2 -type d -name 'root-*' | sort | tail -n 1
}

create_initramfs() {
  local rootdir initfile unreadable f

  rootdir="$(find_ib_rootfs_dir)"
  [ -n "${rootdir}" ] || die "cannot locate Image Builder rootfs"
  # non-root daemons (ubusd, dnsmasq, ntpd) need the libraries and passwd
  unreadable="$(find "${rootdir}/lib" "${rootdir}/usr/lib" -maxdepth 1 -type f -name '*.so*' ! -perm -o=r | head -n 3)"
  for f in etc/passwd etc/group sbin/ubusd; do
    [ ! -f "${rootdir}/${f}" ] || [ -n "$(find "${rootdir}/${f}" -perm -o=r)" ] || unreadable="${unreadable} ${f}"
  done
  [ -z "${unreadable// /}" ] || die "rootfs files not world-readable (default ACL on ${BUILDDIR}?):${unreadable}"
  initfile="${IB_DIR}/target/linux/generic/other-files/init"
  [ -f "${initfile}" ] || die "missing OpenWrt initramfs init: ${initfile}"

  log "creating external initramfs from ${rootdir}"
  [ "${ZBM_KERNEL}" != pve ] || pve_prune_rootfs "${rootdir}"
  install -m 0755 "${initfile}" "${rootdir}/init"
  fakeroot -- sh -c "
    set -eu
    cd '${rootdir}'
    mkdir -p dev
    mknod -m 600 dev/console c 5 1 2>/dev/null || true
    mknod -m 666 dev/null c 1 3 2>/dev/null || true
    mknod -m 666 dev/zero c 1 5 2>/dev/null || true
    mknod -m 666 dev/tty c 5 0 2>/dev/null || true
    mknod -m 660 dev/tty0 c 4 0 2>/dev/null || true
    mknod -m 660 dev/tty1 c 4 1 2>/dev/null || true
    mknod -m 666 dev/random c 1 8 2>/dev/null || true
    mknod -m 666 dev/urandom c 1 9 2>/dev/null || true
    mkdir -p dev/pts
    find . -print0 | cpio --null -o -H newc --owner=0:0 | ${INITRD_COMPRESS_CMD} > '${INITRD}'
  "
}

validate_rootfs() {
  local rootdir krel missing path tpm_mod crb_mod tpm_module_size crb_module_size

  rootdir="$(find_ib_rootfs_dir)"
  [ -n "${rootdir}" ] || die "cannot locate Image Builder rootfs"
  krel="$(kernel_release)"
  missing=0

  log "validating rootfs at ${rootdir}"
  for path in \
    "/init" \
    "/bin/zfsbootmenu" \
    "/lib/profiling-lib.sh" \
    "/lib/zfsbootmenu-core.sh" \
    "/libexec/init.d/50-import-pools" \
    "/libexec/hooks/early-setup.d/30-console-autosize.sh" \
    "/libexec/load_key.d/10-clevis-tpm2" \
    "/libexec/zbm-block-boot" \
    "/lib/zbm-ui.sh" \
    "/lib/zbm-tpm.sh" \
    "/lib/zbm-notify.sh" \
    "/lib/zbm-disks.sh" \
    "/usr/bin/tpm2_eventlog" \
    "/usr/bin/tpm2_pcrextend" \
    "/usr/bin/hexdump" \
    "/usr/sbin/cryptsetup" \
    "/sbin/dmsetup" \
    "/sbin/lvm" \
    "/usr/bin/btrfs" \
    "/usr/bin/tac" \
    "/etc/profile.d/zbm-autostart.sh" \
    "/usr/bin/zbm-kcl-apply" \
    "/usr/bin/zbm-auto-boot" \
    "/usr/bin/zbm-network-up" \
    "/etc/hotplug.d/iface/95-zbm-source-routes" \
    "/etc/hotplug.d/net/20-r8152-eee" \
    "/libexec/osxpve-kexec-initrd" \
    "/libexec/teardown.d/50-osxpve-remoteprocs" \
    "/usr/bin/tput" \
    "/usr/bin/stty" \
    "/usr/bin/udevadm" \
    "/usr/bin/clevis" \
    "/usr/bin/clevis-decrypt-tpm2" \
    "/usr/bin/clevis-encrypt-tpm2" \
    "/usr/bin/tpm2" \
    "/usr/bin/fzf" \
    "/usr/bin/jose" \
    "/usr/bin/jq" \
    "/usr/bin/apk" \
    "/usr/bin/lspci" \
    "/usr/bin/lsusb" \
    "/usr/bin/tcpdump" \
    "/usr/bin/setfont" \
    "/usr/sbin/ss" \
    "/usr/bin/socat" \
    "/usr/bin/nc" \
    "/usr/bin/iperf3" \
    "/usr/sbin/mtr" \
    "/usr/bin/dig" \
    "/usr/bin/arping" \
    "/usr/bin/tracepath" \
    "/usr/bin/ping" \
    "/sbin/ip" \
    "/usr/sbin/ethtool" \
    "/usr/sbin/conntrack" \
    "/usr/sbin/blkid" \
    "/usr/sbin/wpad" \
    "/usr/sbin/wpa_supplicant" \
    "/usr/sbin/kexec" \
    "/usr/sbin/zfs" \
    "/usr/sbin/zpool" \
    "/lib/modules/${krel}/cfg80211.ko" \
    "/lib/modules/${krel}/mac80211.ko" \
    "/lib/modules/${krel}/iwlwifi.ko" \
    "/lib/modules/${krel}/iwldvm.ko" \
    "/lib/modules/${krel}/iwlmvm.ko" \
    "/lib/firmware/${EXTRA_IWLWIFI_FIRMWARE_NAME}" \
    "/lib/firmware/${EXTRA_IWLWIFI_PNVM_NAME}" \
    "/lib/modules/${krel}/atlantic.ko" \
    "/lib/modules/${krel}/i40e.ko" \
    "/lib/modules/${krel}/iavf.ko" \
    "/lib/modules/${krel}/ice.ko" \
    "/lib/modules/${krel}/ixgbe.ko" \
    "/lib/modules/${krel}/ixgbevf.ko" \
    "/lib/firmware/intel/ice/ddp/ice.pkg" \
    "/lib/modules/${krel}/usbnet.ko" \
    "/lib/modules/${krel}/asix.ko" \
    "/lib/modules/${krel}/ax88179_178a.ko" \
    "/lib/modules/${krel}/cdc_ether.ko" \
    "/lib/modules/${krel}/cdc_ncm.ko" \
    "/lib/modules/${krel}/rtl8150.ko" \
    "/lib/modules/${krel}/r8152.ko" \
    "/lib/modules/${krel}/spl.ko" \
    "/lib/modules/${krel}/zfs.ko" \
    $(if [ "${ZBM_ARCH}" = x86_64 ]; then
        printf '%s ' "/lib/modules/${krel}/tpm_crb.ko" "/lib/modules/${krel}/tpm_crb.good.ko"
      elif [ "${ZBM_KERNEL}" = pve ]; then
        printf '%s ' "/lib/modules/${krel}/nvme.ko" "/etc/modules.d/30-pve-kernel" "/usr/sbin/kexec"   # TPM TIS is built in
      else
        printf '%s ' "/lib/modules/${krel}/tpm_tis.ko" "/usr/sbin/kexec"
      fi); do
    if [ ! -e "${rootdir}${path}" ] && [ ! -L "${rootdir}${path}" ]; then
      printf 'missing rootfs path: %s\n' "${path}" >&2
      missing=1
    fi
  done

  if ! grep -Rqs 'owrt.target_kcl_append' "${rootdir}/usr/bin/zbm-kcl-apply"; then
    printf 'missing target KCL support in zbm-kcl-apply\n' >&2
    missing=1
  fi

  # the console must ask for a password from the first prompt on (OpenWrt's login.sh lets root in until
  # zbm-kcl-setup has written ttylogin)
  if ! grep -qs 'fail closed' "${rootdir}/usr/libexec/login.sh" ||
     ! grep -qs "option ttylogin '1'" "${rootdir}/etc/config/system"; then
    printf 'console login is not fail-closed (usr/libexec/login.sh, etc/config/system)\n' >&2
    missing=1
  fi

  # ssh takes an empty root password; it starts before zbm-kcl-setup has set one
  if ! grep -qs '^boot_hook_add preinit_main lock_root' "${rootdir}/lib/preinit/05_lock_root"; then
    printf 'root is not locked before the services start (lib/preinit/05_lock_root)\n' >&2
    missing=1
  fi

  # OpenWrt's failsafe mode (key f early in the boot) is a root shell without a password
  if ! grep -qs 'no failsafe mode' "${rootdir}/lib/preinit/30_failsafe_wait" ||
     grep -RqsE '^[^#]*(ash --login|fs_wait_for_key|dropbear|boot_hook_add failsafe .*(shell|dropbear))' "${rootdir}/lib/preinit"; then
    printf 'failsafe mode is not disabled (lib/preinit)\n' >&2
    missing=1
  fi

  if ! grep -Rqs 'owrt.autostart' "${rootdir}/usr/bin/zbm-kcl-apply"; then
    printf 'missing login autostart KCL support in zbm-kcl-apply\n' >&2
    missing=1
  fi

  if ! grep -Rqs 'zbm-autoboot.failed' "${rootdir}/usr/bin/zbm-auto-boot" ||
     ! grep -Rqs 'zbm-autoboot.failed' "${rootdir}/etc/profile.d/zbm-autostart.sh"; then
    printf 'missing auto-failure gated login autostart support\n' >&2
    missing=1
  fi

  # target options come from inside the encrypted system, never from ZFS properties
  if ! grep -qs 'args="$(read_be_cmdline' "${rootdir}/lib/zfsbootmenu-core.sh"; then
    printf 'zfsbootmenu-core.sh does not read /etc/kernel/cmdline of the boot environment\n' >&2
    missing=1
  fi

  if ! grep -Rqs 'is_zfs_filesystem()' "${rootdir}/lib/zfsbootmenu-core.sh"; then
    printf 'missing is_zfs_filesystem helper in zfsbootmenu-core.sh\n' >&2
    missing=1
  fi

  if ! grep -Rqs 'auto boot failed to load key' "${rootdir}/libexec/zfsbootmenu-init"; then
    printf 'missing auto-boot failure guard in zfsbootmenu-init\n' >&2
    missing=1
  fi

  if grep -Rqs 'exit 0' "${rootdir}/lib/profiling-lib.sh"; then
    printf 'profiling-lib.sh must not exit sourced callers\n' >&2
    missing=1
  fi

  tpm_mod="${rootdir}/lib/modules/${krel}/tpm.ko"
  crb_mod="${rootdir}/lib/modules/${krel}/tpm_crb.ko"
  if [ -e "${tpm_mod}" ] && [ -e "${crb_mod}" ]; then
    if ! tpm_module_size="$(module_this_module_size "${tpm_mod}")"; then
      printf 'cannot read .gnu.linkonce.this_module size from %s\n' "${tpm_mod}" >&2
      missing=1
    elif ! crb_module_size="$(module_this_module_size "${crb_mod}")"; then
      printf 'cannot read .gnu.linkonce.this_module size from %s\n' "${crb_mod}" >&2
      missing=1
    elif [ "${tpm_module_size}" != "${crb_module_size}" ]; then
      printf 'tpm_crb.ko ABI mismatch: this_module size %s, expected %s from tpm.ko\n' \
        "${crb_module_size}" "${tpm_module_size}" >&2
      missing=1
    fi
  fi

  [ "${missing}" = "0" ] || die "rootfs validation failed"
}

# The armsr release kernel has no kexec syscall at all ("kexec_load failed:
# Function not implemented"), so ZFSBootMenu cannot hand over to the booted
# environment's kernel. Rebuild that same kernel - the SDK's .config, OpenWrt's
# patches for the tag, the SDK toolchain - with CONFIG_KEXEC_FILE only: plain
# KEXEC needs PM_SLEEP_SMP, which changes struct device and with it the ABI of
# every module the Image Builder installs. Without CPU hotplug the handover
# needs one online CPU: boot ZFSBootMenu with maxcpus=1.
build_kexec_kernel() {
  local w kdir kver khash owrt t make_args

  KEXEC_KERNEL=
  [ "${ZBM_KEXEC_KERNEL:-$([ "${ZBM_ARCH}" = aarch64 ] && echo 1 || echo 0)}" = 1 ] || return 0
  kdir="$(find_sdk_kernel_dir)"
  [ -n "${kdir}" ] && [ -f "${kdir}/.config" ] || die "missing SDK kernel config"
  kver="$(sed -n 's/^LINUX_VERSION-\([0-9.]*\) = \(\.[0-9]*\)$/\1\2/p' "${SDK_DIR}"/target/linux/generic/kernel-* | sort -V | tail -n 1)"
  khash="$(sed -n "s/^LINUX_KERNEL_HASH-${kver} = //p" "${SDK_DIR}"/target/linux/generic/kernel-*)"
  [ -n "${kver}" ] && [ -n "${khash}" ] || die "cannot read the kernel version from the SDK"
  w="${BUILDDIR}/kernel-kexec"
  KEXEC_KERNEL="${w}/linux-${kver}/arch/${KERNEL_ARCH_NAME}/boot/Image"
  # this repository's own kernel patches (patches/kernel-<major.minor>)
  local own="${TOPDIR}/patches/kernel-${kver%.*}" stamp
  stamp="${w}/.stamp-$(cat "${kdir}/.config" "${own}"/*.patch 2>/dev/null | sha256sum | cut -c1-16)"
  if [ -f "${KEXEC_KERNEL}" ] && [ -f "${stamp}" ]; then
    log "using cached kexec kernel: ${KEXEC_KERNEL}"
    return 0
  fi

  log "building the ${OWRT_TARGET} kernel ${kver} with CONFIG_KEXEC_FILE"
  download_checked "https://cdn.kernel.org/pub/linux/kernel/v${kver%%.*}.x/linux-${kver}.tar.xz" \
    "${BUILDDIR}/downloads/linux-${kver}.tar.xz" "${khash}"
  download "https://github.com/openwrt/openwrt/archive/refs/tags/v${OPENWRT_VERSION}.tar.gz" \
    "${BUILDDIR}/downloads/openwrt-v${OPENWRT_VERSION}.tar.gz"
  rm -rf "${w}"
  mkdir -p "${w}/staging/usr/include" "${w}/staging/usr/lib"
  tar -C "${w}" -xzf "${BUILDDIR}/downloads/openwrt-v${OPENWRT_VERSION}.tar.gz" \
    "openwrt-${OPENWRT_VERSION}/target/linux/generic" "openwrt-${OPENWRT_VERSION}/target/linux/${OWRT_TARGET%%/*}"
  local o="${w}/openwrt-${OPENWRT_VERSION}/target/linux" l="${w}/linux-${kver}" pv="${kver%.*}" d p
  # the patches must be the ones the SDK's kernel was built with
  for d in backport pending hack; do
    diff -rq "${o}/generic/${d}-${pv}" "${SDK_DIR}/target/linux/generic/${d}-${pv}" >/dev/null \
      || die "OpenWrt v${OPENWRT_VERSION} generic/${d}-${pv} differs from the SDK's"
  done
  tar -C "${w}" -xJf "${BUILDDIR}/downloads/linux-${kver}.tar.xz"
  # OpenWrt's Kernel/Patch/Default: target files, generic files, then the patches
  [ ! -d "${o}/${OWRT_TARGET%%/*}/files" ] || cp -a "${o}/${OWRT_TARGET%%/*}/files/." "${l}/"
  [ ! -d "${o}/generic/files" ] || cp -a "${o}/generic/files/." "${l}/"
  [ ! -d "${o}/generic/files-${pv}" ] || cp -a "${o}/generic/files-${pv}/." "${l}/"
  for d in "${o}/generic/backport-${pv}" "${o}/generic/pending-${pv}" "${o}/generic/hack-${pv}" \
           "${o}/${OWRT_TARGET%%/*}/patches-${pv}" "${own}"; do
    [ -d "${d}" ] || continue
    for p in $(find "${d}" -maxdepth 1 -name '*.patch' | sort); do
      patch -d "${l}" -p1 -s -N --no-backup-if-mismatch < "${p}" || die "kernel patch failed: ${p}"
    done
  done

  t="$(find_sdk_toolchain_dir)"
  make_args=(ARCH="${KERNEL_ARCH_NAME}" CROSS_COMPILE="$(sdk_cross_prefix)" LOCALVERSION=
    KBUILD_BUILD_USER=builder KBUILD_BUILD_HOST=buildhost KBUILD_BUILD_VERSION=0)
  cp "${kdir}/.config" "${l}/.config"
  (
    export STAGING_DIR="${w}/staging" PATH="${t}/bin:${PATH}:${SDK_DIR}/staging_dir/host/bin"
    cd "${l}"
    ./scripts/config --enable KEXEC_FILE --disable CRASH_DUMP --set-str INITRAMFS_SOURCE ""
    make "${make_args[@]}" olddefconfig >/dev/null
    grep -qx 'CONFIG_KEXEC_FILE=y' .config || die "CONFIG_KEXEC_FILE did not stick"
    make "${make_args[@]}" -j"${JOBS}" Image
  ) > "${w}/build.log" 2>&1 || die "kernel build failed, see ${w}/build.log"
  [ -f "${KEXEC_KERNEL}" ] || die "kernel build produced no ${KEXEC_KERNEL}"
  # only kexec-related options may differ from the release kernel's
  diff <(grep '^CONFIG_' "${kdir}/.config" | sort) <(grep '^CONFIG_' "${l}/.config" | sort) \
    | sed -n 's/^[<>] //p' | grep -vE '^CONFIG_(KEXEC_CORE|KEXEC_FILE|ARCH_SELECTS_KEXEC_FILE|TRANS_TABLE|CRYPTO_SHA256|INITRAMFS_[A-Z_]*)=' \
    | sed 's/^/  unexpected config change: /' | tee "${w}/config-diff" | head -n 5 || true
  [ ! -s "${w}/config-diff" ] || die "the kexec kernel's config drifted from the release kernel's"
  rm -rf "${o%/target/linux}" "${l:?}"/{Documentation,tools/testing}
  touch "${stamp}"
}

build_uki() {
  local kernel osrel cmdline krel

  kernel="${IB_DIR}/bin/targets/${OWRT_TARGET}/openwrt-${OPENWRT_VERSION}-${OWRT_TARGET_DASH}-generic-kernel.bin"
  if [ ! -f "${kernel}" ]; then
    # a rootfs-only build writes no bin/targets; the Image Builder carries the
    # same kernel (the release's generic-kernel.bin) in its build dir
    kernel="$(find "${IB_DIR}/build_dir" -path "*/${OWRT_SUBTARGET_DIR}/generic-kernel.bin" -type f | head -n 1)"
  fi
  [ -f "${kernel}" ] || die "missing Image Builder kernel: ${kernel}"
  if [ "${ZBM_KERNEL}" = pve ]; then
    kernel="$(pve_kernel_image)"
  else
    build_kexec_kernel
    [ -z "${KEXEC_KERNEL}" ] || kernel="${KEXEC_KERNEL}"
  fi
  [ -f "${INITRD}" ] || die "missing initramfs: ${INITRD}"
  if [ ! -f "${STUB}" ] && [ "${ZBM_ARCH}" != x86_64 ]; then
    # the target architecture's stub, from Debian's systemd-boot-efi
    debian_extract "$([ "${ZBM_ARCH}" = aarch64 ] && echo arm64 || echo "${ZBM_ARCH}")" systemd-boot-efi "${BUILDDIR}/stub-root"
    STUB="${BUILDDIR}/stub-root/usr/lib/systemd/boot/efi/${EFI_STUB_NAME}"
  fi
  [ -f "${STUB}" ] || die "missing systemd EFI stub: ${STUB}"

  mkdir -p "${OUTDIR}" "${BUILDDIR}"
  osrel="${BUILDDIR}/openwrt-zbm.os-release"
  cmdline="${BUILDDIR}/empty-cmdline"
  krel="$(kernel_release)"
  : > "${cmdline}"

  cat > "${osrel}" <<EOF
ID=openwrt
NAME="OpenWrt ZBM Clevis Lab"
PRETTY_NAME="OpenWrt ${OPENWRT_VERSION} ZBM Clevis Lab"
VERSION_ID="${OPENWRT_VERSION}"
EOF

  log "building UKI ${UKI}"
  $([ "${ZBM_KERNEL}" = pve ] && echo pve_ukify || echo run ukify) build \
    --linux "${kernel}" \
    --initrd "${INITRD}" \
    --cmdline "@${cmdline}" \
    --os-release "@${osrel}" \
    --uname "${krel}" \
    --stub "${STUB}" \
    --efi-arch "${EFI_ARCH}" \
    --output "${UKI}"

  run ukify inspect "${UKI}"
}

validate_uki_initrd() {
  local rootdir krel work path root_path uki_path root_hash uki_hash
  local -a required_paths

  rootdir="$(find_ib_rootfs_dir)"
  [ -n "${rootdir}" ] || die "cannot locate Image Builder rootfs"
  krel="$(kernel_release)"

  work="${BUILDDIR}/validate-uki-initrd"
  rm -rf "${work}"
  mkdir -p "${work}/extract"

  if [ "${ZBM_ARCH}" = x86_64 ]; then
    required_paths=(
      "lib/modules/${krel}/tpm_crb.ko"
      "lib/modules/${krel}/tpm_crb.good.ko"
      "lib/modules/${krel}/atlantic.ko"
      "lib/modules/${krel}/i40e.ko"
      "lib/modules/${krel}/iavf.ko"
      "lib/modules/${krel}/ice.ko"
      "lib/modules/${krel}/ixgbe.ko"
      "lib/modules/${krel}/ixgbevf.ko"
      "lib/firmware/intel/ice/ddp/ice.pkg"
    )
  elif [ "${ZBM_KERNEL}" = pve ]; then
    required_paths=(
      "lib/modules/${krel}/zfs.ko"
      "lib/modules/${krel}/nvme.ko"
      "etc/modules.d/30-pve-kernel"
      "usr/sbin/kexec"
    )
  else
    required_paths=(
      "lib/modules/${krel}/tpm_tis.ko"
      "lib/modules/${krel}/tpm_tis_core.ko"
      "usr/sbin/kexec"
    )
  fi

  cp -f "${UKI}" "${work}/uki.efi"
  # the host's objcopy reads only its own architecture's PE files
  run "$([ "${ZBM_ARCH}" = x86_64 ] && echo objcopy || echo "${ZBM_ARCH}-linux-gnu-objcopy")" \
    --dump-section ".initrd=${work}/initrd.img" "${work}/uki.efi"
  (
    cd "${work}/extract"
    case "${INITRD_COMPRESS}" in
      gzip) gzip -dc "${work}/initrd.img" ;;
      none) cat "${work}/initrd.img" ;;
    esac | cpio -id --quiet "${required_paths[@]}"
  )

  for path in "${required_paths[@]}"; do
    root_path="${rootdir}/${path}"
    uki_path="${work}/extract/${path}"
    [ -f "${root_path}" ] || die "missing rootfs path: ${root_path}"
    [ -f "${uki_path}" ] || die "missing ${path} in UKI initrd"
    root_hash="$(sha256sum "${root_path}" | awk '{print $1}')"
    uki_hash="$(sha256sum "${uki_path}" | awk '{print $1}')"
    if [ "${root_hash}" != "${uki_hash}" ]; then
      die "UKI initrd ${path} mismatch: ${uki_hash}, expected ${root_hash}"
    fi
  done
}

main() {
  for tool in git curl make gcc g++ python3 perl awk sed tar cpio gzip xz rsync zstd patch strip objcopy readelf ukify autoconf automake libtoolize pkg-config bison flex fakeroot; do
    need "${tool}"
  done

  mkdir -p "${BUILDDIR}" "${SRCDIR}" "${OUTDIR}"
  # Image files must get the modes their packages ask for. A default ACL on
  # the build directory overrides the umask (other::--x left libc.so and
  # /etc/passwd unreadable to the ubus user: ubusd never came up and procd
  # waited for it forever, with nothing on the console).
  umask 022
  if command -v setfacl >/dev/null 2>&1; then
    setfacl -R -k "${BUILDDIR}" "${OUTDIR}" 2>/dev/null || true
  fi

  log "versions: OpenWrt=${OPENWRT_VERSION} ZFSBootMenu=${ZFSBOOTMENU_REF} Clevis=${CLEVIS_REF} OpenZFS=${OPENZFS_REF}"
  prepare_openwrt_tools
  prepare_sdk_staging
  build_patched_kexec
  prepare_files_overlay
  build_openzfs
  build_imagebuilder_rootfs
  create_initramfs
  validate_rootfs
  build_uki
  validate_uki_initrd

  log "UKI=${UKI}"
}

main "$@"
