#!/bin/bash
# Tests of overlay/lib/zbm-tpm.sh that need no TPM: ./lab/test-tpm-lib.sh
set -u
LIB="$(cd "$(dirname "$0")/.." && pwd)/overlay/lib/zbm-tpm.sh"
T="$(mktemp -d)"; trap 'rm -rf "${T}"' EXIT
mkdir "${T}/pcr"; failed=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; failed=1; fi; }
lib() { ( export ZBM_PCR_DIR="${T}/pcr" ZBM_CMDLINE="${T}/cmdline" ZBM_EVENTLOG=/nonexistent; . "${LIB}"; "$@" ) 2>/dev/null; }
# boot OPTIONS [MEASURED]: the PCRs the firmware and systemd-stub would leave
boot() {
  local i
  for i in 0 1 2 4 5 7; do printf '%064d\n' "${i}" >"${T}/pcr/${i}"; done
  printf '%s\n' "$1" >"${T}/cmdline"
  python3 -I -c 'import hashlib, sys
h = lambda b: hashlib.sha256(b).digest()
v = h(bytes(32) + h(sys.argv[1].encode("utf-16le") + b"\0\0")).hex().upper()
for p in ("9", "12"): open(f"{sys.argv[2]}/{p}", "w").write(v + "\n")' "${2-$1}" "${T}/pcr"
}

boot 'console=ttyS0 owrt.ssh_pubkey="ssh-ed25519 AAAA me" owrt.host=a'
check "measured options are accepted" 'lib zbm_options_measured'
lib zbm_state_now >"${T}/state"
check "same boot: no difference" '[ -z "$(lib zbm_state_diff "${T}/state")" ]'
check "the state holds no option values" '! grep -qE "AAAA|ttyS0" "${T}/state"'
check "required PCRs are always there" '[ "$(ZBM_CLEVIS_PCR_IDS=16 lib zbm_pcr_ids)" = 0,2,4,7,9,12,16 ]'
boot 'console=ttyS0 owrt.ssh_pubkey="ssh-ed25519 BBBB me" owrt.ttylogin=0'
check "changed options are named once" \
  '[ "$(lib zbm_state_diff "${T}/state")" = "boot options: owrt.ssh_pubkey, +owrt.ttylogin, -owrt.host" ]'
printf '%064d\n' 77 >"${T}/pcr/4"
check "a changed boot loader is named" 'lib zbm_state_diff "${T}/state" | grep -q "^boot loader or this image$"'
boot 'console=ttyS0 owrt.ssh_pubkey="ssh-ed25519 AAAA me" owrt.host=a'
printf '%064d\n' 77 >"${T}/pcr/4"; printf '%064d\n' 78 >"${T}/pcr/9"
check "a new image is not reported as changed options" \
  '[ "$(lib zbm_state_diff "${T}/state")" = "boot loader or this image" ]'
boot 'owrt.wifi_ssid="Дом №1 😀 100% \x41"'
check "non-ASCII options are accepted" 'lib zbm_options_measured'
boot 'a=1' 'a=2'
check "options other than the measured ones are refused" '! lib zbm_options_measured'
boot 'a=1'; printf '%064d\n' 0 >"${T}/pcr/12"
check "a firmware without TPM support is refused" '! lib zbm_options_measured'
check "... unless the owner accepts it" 'ZBM_CLEVIS_ALLOW_UNMEASURED=1 lib zbm_options_measured'
why() { zbm_why "$@"; printf '%s\n' "${ZBM_WHY[@]}"; }
echo >"${T}/empty"
check "a seal of an older image is called that" 'lib why "${T}/empty" 1 | grep -q "sealed by an older image"'
check "... and without a state file too" 'lib why "${T}/none" 1 | grep -q "sealed by an older image"'
boot 'a=1'; lib zbm_state_now >"${T}/state"
check "a seal that does not open at the same boot is named" 'lib why "${T}/state" 1 | grep -q "^Nothing changed"'
exit "${failed}"
