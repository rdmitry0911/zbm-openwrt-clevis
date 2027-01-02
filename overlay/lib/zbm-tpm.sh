#!/bin/bash
# TPM side of zbm-openwrt-clevis: which PCRs a seal binds, whether the boot
# options are measured at all, what changed since the approved boot, and closing
# the seal before another kernel runs.

[ -n "${_ZBM_TPM:-}" ] && return 0
_ZBM_TPM=1

# Always bound, whatever clevis.pcr_ids says:
#   0 firmware code, 2 option ROMs and EFI drivers (rEFInd's drivers_* too),
#   4 boot loader and UKI, 7 Secure Boot state,
#   9 kernel command line and initramfs, 12 kernel command line (systemd-stub)
ZBM_PCR_REQUIRED="0 2 4 7 9 12"
ZBM_EVENTLOG="${ZBM_EVENTLOG:-/sys/kernel/security/tpm0/binary_bios_measurements}"
ZBM_CMDLINE="${ZBM_CMDLINE:-/proc/cmdline}"
ZBM_PCR_DIR="${ZBM_PCR_DIR:-/sys/class/tpm/tpm0/pcr-sha256}"
export TPM2TOOLS_TCTI="${TPM2TOOLS_TCTI:-device:/dev/tpmrm0}"

zbm_pcr_ids() {
  # shellcheck disable=SC2086
  printf '%s\n' ${ZBM_PCR_REQUIRED} $(printf '%s' "${ZBM_CLEVIS_PCR_IDS:-1,4,5,7,9}" | tr -c '0-9' ' ') \
    | awk '$1 <= 23' | sort -n -u | tr '\n' ',' | sed 's/,$//'
}

zbm_pcr_now() { tr 'A-F' 'a-f' 2>/dev/null <"${ZBM_PCR_DIR}/$1"; }
zbm_have_tpm() { [ -c /dev/tpmrm0 ] && [ -r "${ZBM_PCR_DIR}/9" ]; }

# The boot options carry policy (keys, passwords, what to boot). They are part of
# the measured state only if the firmware offered a TPM to the boot loader, so
# this is checked, not assumed. systemd-stub makes one measurement into PCR 12:
# the options in UTF-16 with a final NUL. That PCR must follow from /proc/cmdline.
zbm_options_measured() {
  local digest
  [ "${ZBM_CLEVIS_ALLOW_UNMEASURED:-0}" = 1 ] && return 0
  digest="$({ tr -d '\n' <"${ZBM_CMDLINE}" | _zbm_utf16; printf '\\x00\\x00'; } | _zbm_sha256)"
  digest="$(printf '%064d%s' 0 "${digest}" | sed 's/../\\x&/g' | _zbm_sha256)"
  [ "${digest}" = "$(zbm_pcr_now 12)" ] || _zbm_options_in_log
}

# "\x41\x42..." -> sha256 of those bytes
_zbm_sha256() { printf '%b' "$(cat)" | sha256sum | cut -d' ' -f1; }

# UTF-8 -> UTF-16LE as "\x41\x00..."
_zbm_utf16() {
  hexdump -v -e '/1 "%u\n"' | awk '
    function u(c) { printf "\\x%02x\\x%02x", c % 256, int(c / 256) }
    function out(c) { if (c < 65536) u(c); else { c -= 65536; u(55296 + int(c / 1024)); u(56320 + c % 1024) } }
    $1 < 128 { out($1); next }
    $1 < 192 { c = c * 64 + $1 - 128; if (--n == 0) out(c); next }
    $1 < 224 { c = $1 - 192; n = 1; next }
    $1 < 240 { c = $1 - 224; n = 2; next }
    { c = $1 - 240; n = 3 }'
}

# Other loaders: the kernel's EFI stub measures the options into PCR 9. The event
# must be in the log and the log must replay to the TPM's PCR 9. Needs a kernel
# with securityfs (OpenWrt's has none).
_zbm_options_in_log() {
  local log rc
  [ -r "${ZBM_EVENTLOG}" ] || mount -t securityfs securityfs /sys/kernel/security 2>/dev/null
  [ -r "${ZBM_EVENTLOG}" ] || return 1
  log="$(mktemp)" || return 1
  # tpm2_eventlog cannot size securityfs files
  cat "${ZBM_EVENTLOG}" >"${log}"
  tpm2_eventlog "${log}" 2>/dev/null | awk -v now="$(zbm_pcr_now 9)" '
    /^- EventNum:/ { pcr = "" }
    /^  PCRIndex:/ { pcr = $2 }
    # tag 0x8f3b22ed, "LOADED_IMAGE::LoadOptions"
    pcr == 9 && /^  Event: "ed223b8f/ { seen = 1 }
    /^pcrs:/ { replay = 1 }
    replay && /^  [a-z0-9_]+:/ { bank = $1 }
    replay && bank == "sha256:" && $1 == "9" { v = $NF; sub(/^0x/, "", v); same = (now != "" && tolower(v) == now) }
    END { exit !(seen && same) }'
  rc=$?
  rm -f "${log}"
  return "${rc}"
}

# The measured state in words, stored next to a seal: PCR values and a salted
# fingerprint of every boot option (never the value). It only explains a refusal;
# the decision itself is the TPM's.
zbm_state_now() {
  local salt="${1:-$(head -c 6 /dev/urandom | hexdump -v -e '/1 "%02x"')}" id arg name
  printf 'salt %s\n' "${salt}"
  for id in $(zbm_pcr_ids | tr , ' '); do printf 'pcr %s %s\n' "${id}" "$(zbm_pcr_now "${id}")"; done
  zbm_split_options <"${ZBM_CMDLINE}" | while IFS= read -r arg; do
    name="${arg%%=*}"
    printf 'opt %s %s\n' "${name}" "$(printf '%s%s' "${salt}" "${arg}" | sha256sum | cut -c1-12)"
  done
}

# one option per line; quoted values keep their spaces
zbm_split_options() {
  awk '{ for (i = 1; i <= length($0); i++) { c = substr($0, i, 1)
           if (c == "\"") q = !q
           if (c == " " && !q) { if (w != "") print w; w = "" } else w = w c } }
       END { if (w != "") print w }'
}

# zbm_state_diff FILE: what differs from the stored state, a line per finding
zbm_state_diff() {
  local old="$1" salt new
  salt="$(awk '$1 == "salt" { print $2; exit }' "${old}")"
  new="$(mktemp)"
  zbm_state_now "${salt}" >"${new}"
  awk '
    BEGIN { what[0] = "firmware"; what[1] = "firmware settings"; what[2] = "EFI drivers or option ROMs"
            what[4] = "boot loader or this image"; what[5] = "partition table or boot order"
            what[7] = "Secure Boot settings"; what[9] = "boot options"; what[12] = "boot options" }
    function add(l, x) { return l == "" ? x : l ", " x }
    FNR == NR { if ($1 == "pcr") p[$2] = $3; if ($1 == "opt") { o[$2] = o[$2] $3; } next }
    $1 == "pcr" { order[++n] = $2; q[$2] = $3 }
    $1 == "opt" { if (!($2 in m)) names[++k] = $2; m[$2] = m[$2] $3 }
    END {
      for (i = 1; i <= k; i++) { x = names[i]; if (!(x in o)) a = add(a, "+" x); else if (o[x] != m[x]) c = add(c, x) }
      for (x in o) if (!(x in m)) r = add(r, "-" x)
      for (i = 1; i <= n; i++) { x = order[i]
        if (!(x in p) || p[x] == q[x]) continue
        s = (x in what) ? what[x] : "PCR " x
        d = c; if (a != "") d = add(d, a); if (r != "") d = add(d, r)
        # PCR 9 holds the options and the initramfs of this image
        if (x == 9 && d == "") { if (p[4] != q[4]) continue; s = what[4] }
        if (x == 12 && d != "" && p[9] != q[9]) continue
        if ((x == 9 || x == 12) && d != "") s = s ": " d
        print s }
    }' "${old}" "${new}"
  rm -f "${new}"
}

# who can log in to this runtime, for the operator to recognise
zbm_ssh_fingerprint() {
  local key
  key="$(printf '%s' "${ZBM_SSH_PUBKEY:-}" | awk '{ print $2 }')"
  [ -n "${key}" ] || return 1
  key="$(printf '%s' "${key}" | tr '+/' '-_' | tr -d '=' | jose b64 dec -i- -O- | sha256sum | cut -d' ' -f1 | sed 's/../\\x&/g')"
  # shellcheck disable=SC2059
  printf 'SHA256:%s %s' "$(printf "${key}" | jose b64 enc -I- | tr -- '-_' '+/')" \
    "$(printf '%s' "${ZBM_SSH_PUBKEY}" | cut -d' ' -f3-)"
}

# stdin -> JWE bound to the PCRs of this boot
zbm_seal() { clevis encrypt tpm2 "{\"pcr_bank\":\"sha256\",\"pcr_ids\":\"$(zbm_pcr_ids)\"}"; }

# kexec does not reset PCRs: without this, whatever runs next could ask the TPM
# for the key again. After it no seal of this boot opens until a real reboot.
zbm_seal_close() {
  zbm_have_tpm || return 0
  tpm2_pcrextend "9:sha256=$(printf 'zbm-openwrt-clevis: handed over' | sha256sum | cut -d' ' -f1)" 2>/dev/null
}

zbm_wipe() {
  local f
  for f in "$@"; do
    [ -f "${f}" ] || continue
    dd if=/dev/zero of="${f}" bs="$(wc -c <"${f}")" count=1 conv=notrunc 2>/dev/null
    rm -f "${f}"
  done
}

# zbm_why STATE_FILE HAVE_SEAL -> ZBM_WHY: the lines the operator decides on
zbm_why() {
  local diff line
  ZBM_WHY=()
  if [ -z "$2" ]; then
    ZBM_WHY=("No trusted start is stored yet.")
  elif ! grep -q '^pcr ' "$1" 2>/dev/null; then
    ZBM_WHY=("This start differs from the trusted one (sealed by an older image, no details).")
  else
    diff="$(zbm_state_diff "$1")"
    if [ -z "${diff}" ]; then
      ZBM_WHY=("Nothing changed since the last trusted start, but its seal does not open:"
        "the seal was damaged or replaced, or the TPM was cleared.")
      return 0
    fi
    ZBM_WHY=("Changed since the last trusted start:")
    while IFS= read -r line; do ZBM_WHY+=("  ${line}"); done <<<"${diff}"
    case "${diff}" in *owrt.ssh_pubkey*) ZBM_WHY+=("SSH access now: $(zbm_ssh_fingerprint)") ;; esac
    ZBM_WHY+=("Continue only if these changes are yours.")
  fi
}
