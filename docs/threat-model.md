# Threat model

## Scope

This package is a measured pre-boot runtime that unlocks an encrypted root and
starts the operating system on it: an encrypted ZFS root through a donor
`ZFSBootMenu` runtime, or a LUKS2 root (with or without LVM) through
`zbm-block-boot`.

Validated chain:

`UEFI -> rEFInd -> OpenWrt UKI -> zbm-auto-boot -> zbm-start -> load-key hook / clevis -> donor ZBM runtime -> kexec -> target OS`

## Motivation for the trust boundary

The key design problem is not only how to boot encrypted ZFS, but how to avoid
typing the decryption key into an environment whose trust level is unknown.

`ZFSBootMenu` already knows how to boot encrypted ZFS systems, but by itself it
expects a human to provide the passphrase. On a remote machine that is not a
sufficient trust model. The operator first needs confidence that the current
boot environment is still the same environment that was previously inspected
and trusted.

That is why `clevis` and TPM measurements are introduced. They provide the
automatic trust check before the clear-text key is released.

That is also why OpenWrt is placed in front of donor `ZFSBootMenu`. `ZFSBootMenu`
is not a full operating system and does not try to prevent a person at the
console from interfering while the operator is typing the key. OpenWrt is used
as the minimal complete runtime that can require normal authenticated access
before the manual fallback path is exposed.

## Protected assets

The design tries to protect:

- the clear-text passphrase or key material of the root
- the decision whether the target system is allowed to boot automatically
- the integrity of the measured OpenWrt UKI used as the policy runtime
- the integrity of the TPM-sealed `JWE` used for later automatic boots
- operator access to the fallback OpenWrt runtime

## Guarded perimeter

The guarded perimeter is the measured `zbm-openwrt-clevis` runtime itself and
the boot context that launches it.

Its responsibility is limited and explicit:

- obtain the key that unlocks the encrypted ZFS root
- obtain it automatically only if the measured environment is still trusted
- refuse automatic unlock when that trust decision no longer holds
- notify the operator and wait for a manual decision whether to continue

The runtime is allowed to see the encrypted form of the key material, but not
to turn it into clear-text key material unless the current measured state still
matches the manually approved state from the last successful reseal.

## Trusted components and assumptions

The current model trusts:

- firmware, TPM, and the PCR event chain
- `rEFInd` as the top-level loader
- the OpenWrt UKI image itself
- the donor `ZFSBootMenu` runtime shipped inside the UKI
- the OpenZFS userspace and kernel modules staged into the UKI
- the local operator during the manual reseal path

It also assumes:

- the target root is really encrypted, with ZFS native encryption or LUKS2
- for ZFS, the encryption root has a valid `keylocation=file://...`
- the place of the seal is persistent across boots
- the TPM state is preserved across boots after the first successful reseal

## Security goals

The intended goals are:

- automatic boot should succeed only when the expected measured boot state is present
- after any relevant boot-image change, the old sealed secret should stop working
- fallback to OpenWrt must not expose a passwordless shell
- manual and automatic `ZBM` entry must not run concurrently
- normal boot should stay read-only except for the narrow reseal write path

## Threats the design tries to resist

### Modified UKI or boot path

If the UKI or other measured boot components change, the old TPM-sealed secret
should stop decrypting. This is the normal reason for the first fallback to
OpenWrt after a rebuild.

### Tampered `JWE` storage

The `JWE` may be stored in:

- ZFS properties
- EFI variables
- a VFAT filesystem

These locations are not trusted by themselves. The actual gate is still TPM
policy. A modified stored `JWE` should fail `clevis decrypt` or fail `zfs
load-key -n` verification.

### Replay of stale secrets

An old secret bound to old PCR values should stop working after relevant boot
changes, forcing a manual reseal.

### Modified external `rEFInd` options

The options decide who may log in (`owrt.ssh_pubkey`, `owrt.ttylogin`), so they
must be part of the trusted state. They are, twice: `systemd-stub` measures the
command line it receives from the loader into PCR 12, and the Linux EFI stub
measures it into PCR 9 (`EV_EVENT_TAG`, "LOADED_IMAGE::LoadOptions"). Both PCRs
are always part of the seal, whatever `clevis.pcr_ids` says.

This depends on the firmware offering its TPM protocol to the boot loader. The
runtime therefore verifies it on every boot instead of assuming it: PCR 12 must
have exactly the value that follows from `/proc/cmdline`. (With another stub and
a kernel that has securityfs, the PCR 9 event in the TPM event log is checked
instead.) Otherwise there is no automatic unlock and no new seal, only a start
with the passphrase (`clevis.allow_unmeasured_options=yes` turns this off).

### Data on the disk that the encryption does not cover

Some of what the boot path reads is not authenticated by the encryption. None
of it may decide what runs:

- ZFS properties, including user properties, are neither encrypted nor
  authenticated. `org.zfsbootmenu:commandline` and `org.zfsbootmenu:rootprefix`
  are ignored; the target's command line is `/etc/kernel/cmdline` inside the
  boot environment. (Before, `init=/bin/sh` in a property gave a root shell
  with the root unlocked.)
- A boot environment, and a separate `/boot`, must belong to the encryption
  root that was unlocked in this boot. A foreign or unencrypted dataset with
  a prepared kernel is not started automatically.
- The LUKS2 header is not authenticated. The sealed key carries a hash of the
  segments and digests and is refused for any other header. A volume without a
  real cipher is refused.
- Which of several systems starts (`bootfs`, the LUKS2 token) is not
  authenticated either. Whoever writes to the disk can select another system, but
  only among the encrypted ones, and on btrfs not a read-only subvolume or one with
  `snapshot` in its path. If an old system must not start, delete it or name the right one in the options.
- For LUKS, root and `/boot` must lie on volumes unlocked in this boot, all the
  way down the device stack. Anything else starts only by hand, marked as not
  encrypted, or in an entry with `clevis.decrypt=no`, where nothing is unlocked
  automatically. Neither gets a seal, and the TPM seal is closed before them, too.
  In such an entry a planted unencrypted system can start in place of yours: do
  not type a passphrase into a system that was not expected to ask.
- The saved state (what the last trusted start looked like) is not
  authenticated either. It is only shown, never used for a decision. When the
  SSH key option differs, the screen shows the fingerprint that is active now.

### Access to the key after the hand-over

`kexec` does not reset the PCRs, so the target system could unseal the key. The
runtime extends PCR 9 right before the hand-over: from then until the next
reboot the TPM refuses. Key files are wiped, LUKS mappings closed.

### Unauthorized access to fallback OpenWrt

The image defaults to:

- a static `/etc/config/system` with `ttylogin=1`;
- its own `/usr/libexec/login.sh` (fail closed): password-less root only when
  `zbm-kcl-setup` has finished and `owrt.ttylogin=0` asked for it, and no
  console login at all while `root` has no password hash;
- `lib/preinit/05_lock_root`: `root` is locked before any service starts, so
  `ssh` accepts only the password or key from the options;
- no failsafe mode: `lib/preinit/30_failsafe_wait` replaces OpenWrt's question
  for the `f` key.

Access becomes possible only after a valid password hash or SSH key is applied
from `kcl`.

Before 2026-12-23 the image relied on `zbm-kcl-setup` (rc.d S19) to write
`ttylogin`, kept OpenWrt's `login.sh` (`login -f root` unless `ttylogin=1`) and
an empty root password: a console opened before S19 was a root shell, which
could unseal the pool key from the TPM.

Images up to 0.96 have two more such ways in. `f` and `Enter` at the early
prompt "Press the [f] key" gave a root shell without a password on the console.
And `ssh` let `root` in without a password: for some seconds of every start,
until `zbm-kcl-setup` had set the hash, and always without
`owrt.root_password_hash`.

In the validated image, leaving the donor `ZBM` TUI by `Ctrl-C` returns to the
protected OpenWrt system rather than exposing a recovery shell.

### Manual/automatic race

`zbm-auto-boot` and manual `zbm-start` share the same lock. Manual `zbm-start`
refuses to start while the automatic phase is still active.

## Threats not solved by this package

The package does not try to solve:

- compromise of firmware or the TPM itself
- kernel-level compromise inside OpenWrt or the target OS after boot
- physical attacks with full control of RAM while the machine is already running
- operator compromise after the operator has valid root password or valid SSH key
- confidentiality of Telegram notifications
- secure delivery of secrets if they are intentionally placed in insecure `kcl`
- compromise of the target operating system after control has already passed to
  the target kernel and `initramfs/initrd`

## Residual risks

- An older image and its old seal still work together: whoever has both the disk
  and the machine can put them back. Images up to 0.96 have weaknesses fixed
  later. After leaving such an image change the key (`zfs change-key`, or
  replace the LUKS passphrase slot and `cryptsetup reencrypt`), not only the seal.
- The seal proves the boot runtime, not the disk. Someone with the machine can put
  in another encrypted system with a seal of its own. That does not give them your
  key, but the system may imitate yours: the SSH host key of the started system
  tells them apart, so do not ignore a changed one.
- `clevis` unseals without an encrypted TPM session. With a discrete TPM chip the
  secret can be read on its bus. A firmware TPM (fTPM, PTT) has no such bus.
  Against that, a passphrase at every start is the only protection here:
  `clevis.decrypt=no` for ZFS; for LUKS choose `o` (boot once).
- dm-crypt without an integrity layer does not detect changed blocks. ZFS
  native encryption does.
- Option values are visible to anyone who can read the ESP: password hash,
  Wi-Fi key, Telegram token. Being measured protects them against change, not
  against reading.

## Why target OS updates do not force a manual unlock

The target kernel, target `initramfs/initrd`, and target-side decryption
content all live inside the encrypted ZFS root.

As long as the measured OpenWrt runtime and its trusted launch context do not
change, updating the target operating system does not by itself require another
manual password entry. Automatic boot can continue because the trust gate is
the measured `zbm-openwrt-clevis` runtime, not the changing contents inside
the already protected encrypted root.

## Read-only vs read-write boundary

The normal path is read-only. Writes happen only after the operator typed the
passphrase, and only for:

- the seal and its state (ZFS properties, EFI variables, files, LUKS2 tokens
  and one key slot)
- moving the kernel options of an older installation into
  `/etc/kernel/cmdline`, when the operator agrees

The filesystems on LUKS are mounted read-only and without journal replay, so
a hibernated system is not damaged.

## Telegram notifications

If `clevis.CHAT_ID` and `clevis.API_TOKEN` are present, one message is sent when
the automatic start is refused: host, reason (names of changed options, never
their values), and the `ssh` command. This is telemetry, not a security
boundary: anyone in the chat reads it.

## Recommended operational policy

- Keep `owrt.ttylogin=1`.
- Keep `root` locked in the base image and set `owrt.root_password_hash` only
  when you actually want console access.
- Use a single trusted SSH key through `owrt.ssh_pubkey`.
- Treat `owrt.ttylogin=0` as an insecure debug mode.
- After changing the image or its options, log in once, read what changed, and
  enter the passphrase only if those changes are yours.
- Keep the passphrase itself; the seal is a convenience, not a backup.
