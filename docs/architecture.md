# Architecture

## Motivation

> The same runtime also starts systems on LUKS2 and LVM. That path is described
> in [Systems on LUKS and LVM](#systems-on-luks-and-lvm); everything about trust,
> options and the operator applies to both.

The target problem is not just "boot encrypted ZFS" but "boot encrypted ZFS
without giving up trust in the environment that receives the decryption key."

`ZFSBootMenu` already handles encrypted ZFS roots well, but it normally relies
on a human to type the key. For a remote system that is insufficient: the
operator still needs confidence that the place where the key is entered is
trusted. This project adds that trust decision through TPM measurements and
`clevis`.

`ZFSBootMenu` is also not a full operating system. Even when the measured
state is trusted, it does not provide a hardened multi-user runtime that can
enforce normal login boundaries before the operator types the key. OpenWrt is
used as a minimal complete system that can require password-protected entry
before the manual fallback path is available.

## Goal

The design keeps the clear-text ZFS key out of persistent storage and uses a small OpenWrt runtime as the policy and orchestration layer before the real operating system is started.

The target system itself, including `vmlinuz`, `initramfs/initrd`, and the
target-side decryption material needed after handoff, lives on a fully
encrypted ZFS root. The target system is not unlocked directly by firmware or
by the target initramfs. Instead, a separate boot runtime does the following:

1. starts in a measured UKI
2. receives policy from the kernel command line provided by `rEFInd`
3. attempts `clevis`-based key recovery
4. feeds the recovered key into the donor `ZFSBootMenu` runtime
5. reads the target kernel and `initramfs/initrd` from the encrypted ZFS root
6. boots the target system by `kexec`

Once control reaches the target `initramfs/initrd`, that environment already
has what it needs for its own side of the boot, so the remaining encrypted
root handling is not blocked on another human interaction.

## Boot chain

The validated chain is:

`UEFI -> rEFInd -> OpenWrt UKI -> zbm-auto-boot -> zbm-start -> load-key hook / clevis -> donor ZBM runtime -> kexec -> target kernel + initramfs -> target OS`

Visual flow:

```text
+--------+      +--------+      +---------------------+
|  UEFI  | ---> | rEFInd | ---> | zbm-openwrt-clevis  |
+--------+      +--------+      | OpenWrt UKI runtime |
                                +----------+----------+
                                           |
                                           | kcl policy
                                           v
                                +----------+----------+
                                | zbm-auto-boot /     |
                                | zbm-start           |
                                +----------+----------+
                                           |
                                           | load-key hook
                                           v
                                +----------+----------+
                                | clevis + TPM policy |
                                +----+-----------+----+
                                     |           |
                      trusted state   |           | untrusted / changed state
                        auto unlock   |           | notify operator, wait for
                                     v           | manual decision
                                +----+-----------+----+
                                | donor ZFSBootMenu   |
                                | runtime             |
                                +----------+----------+
                                           |
                                           | reads kernel + initramfs
                                           | from encrypted ZFS root
                                           v
                                +----------+----------+
                                | kexec into target   |
                                | kernel + initramfs  |
                                +----------+----------+
                                           |
                                           v
                                +----------+----------+
                                | target OS on        |
                                | encrypted ZFS root  |
                                +---------------------+
```

Notes:

- `rEFInd` loads a single OpenWrt UKI, not a split `kernel + initrd` entry.
- The UKI is built with an empty embedded `.cmdline`; operational policy comes from external `rEFInd` options.
- OpenWrt uses a donor `ZFSBootMenu` runtime instead of re-implementing the boot environment and kernel selection logic from scratch.

## Relation to rEFInd

`rEFInd` is responsible for:

- loading `OPENWRT.EFI`
- providing the operational kernel command line
- remaining the stable top-level boot manager

Important caveat:

- security-critical policy carried in external `rEFInd` options is protected
  only by the PCRs you actually bind in `clevis.pcr_ids`
- PCR 9 and 12 cover the external `kcl`; they are always part of the seal, and the
  runtime verifies on every boot that the options really were measured
- changing `rEFInd` arguments therefore changes the measured state and must
  stop automatic boot until a new reseal is performed
- see [threat-model.md](threat-model.md) for the exact security implication

Typical parameters passed from `rEFInd`:

- `clevis.decrypt=yes`
- `clevis.store=zfs|efi|vfat`
- `clevis.file_location=DEV:DIR`
- `owrt.auto_bootfs=rpool/ROOT/ubuntu_iu2exh` or `owrt.auto_root=/dev/vg/root`
- network or Wi-Fi parameters
- OpenWrt SSH public key and root password hash
- optional Telegram notification parameters

The complete `kcl` contract is documented in [kcl-options.md](kcl-options.md).

## Guarded perimeter

The guarded perimeter is the OpenWrt UKI runtime itself plus the environment
that measures and launches it.

Its job is narrow:

- boot as a measured EFI application
- decide whether the current state is still trusted
- recover the ZFS key automatically only in that trusted state
- otherwise stop automatic boot, notify the operator, and wait for a manual
  decision

The runtime can access the encrypted form of the key material, but it must not
be able to turn that into the clear-text ZFS key unless the measured state
still matches the state that was manually approved by the operator during the
last reseal.

## Runtime components

The OpenWrt runtime contains:

- donor `ZFSBootMenu` shell runtime
- OpenZFS kernel modules and userspace
- `clevis`, `tpm2-tools`, `jose`, `jq`
- `dropbear`
- helper wrappers for boot lifecycle, locking, and command-line processing
- `efivar` and `efivarfs` support
- `vfat` support for file-backed `JWE` storage
- `mc`
- `nano-plus`

## Automatic and manual lifecycle

Two modes use the same `ZBM` entry path:

- automatic mode:
  `rc.local -> zbm-auto-boot -> zbm-start -> zfsbootmenu-init -> load-key hook`
- manual mode:
  `login/ssh -> zbm-start -> zfsbootmenu-init -> load-key hook`

The key point is that the hook sees the same environment and the same donor runtime in both modes.

The automatic instance is launched from `rc.local`. Normal OpenWrt service startup, local login, and `dropbear` startup are not reordered around it; concurrency is controlled by the shared `ZBM` lock instead.

## Operator interaction

- only one instance may run at a time, automatic or manual
- the automatic start never asks anything; if it is refused, the consoles and
  Telegram say why, and the machine waits
- after a login the unlock screen opens by itself. It shows only what is needed
  to decide: what is locked and what changed since the last trusted start

```text
 rpool/ROOT: locked

 Changed since the last trusted start:
   boot options: +owrt.wifi_psk
 Continue only if these changes are yours.

 Passphrase to boot and trust this state (Enter: other options):
```

The passphrase and `Enter` start the system and seal the key for this state, so
the next start is automatic. An empty `Enter` or an arrow key opens the other
choices:

```text
 > t  Boot and trust this state
   o  Boot once, without trusting this state
   m  Choose the system and kernel
   s  Shell
   r  Reboot
```

Every list works the same way: arrows (also `Home`, `End`, `PgUp`, `PgDn`) and
`Enter`, `Left` or `Esc` to go back. The digit or letter in front of a row
chooses it at once; it also works on terminals that do not send arrow keys.
The complete `ZFSBootMenu` is still there: `zfsbootmenu` in the shell.

The hook distinguishes auto vs manual mode by `/run/zbm-autoboot.done`: before
it exists, prompts are forbidden. `/run/zbm-autoboot.failed` marks a refused
start and opens the unlock screen after the login.

## Several systems

Volumes may share one disk or be spread over several, and one volume may hold
several systems (boot environments, logical volumes, btrfs subvolumes, a common
`/boot`). Which one starts:

| | automatic start | manual start |
| --- | --- | --- |
| named in the options (`owrt.auto_bootfs`, `owrt.auto_root`) | that one | that one, others in the list |
| ZFS pool with `bootfs` | that one | that one, others in the list |
| one system | that one | that one |
| several, nothing chosen yet | refused, says so | a list; the choice at a trusted start is remembered |

The choice is remembered in `bootfs` of the pool, or in the LUKS2 token of the
seal. A pool with `bootfs` goes before LUKS. If several pools have `bootfs`, the
first pool by name wins: set `owrt.auto_bootfs`.

Below the systems the list has rows for snapshots, for unlocking further LUKS
volumes, for systems that are not encrypted, and for another pool or LUKS. A
system that is not offered is named there with the reason (`/boot` not encrypted,
or on a volume that is still locked).

- **Kernels of a shared `/boot`** are offered only with the root that has their
  modules.
- **Data volumes** are never sealed, even if the passphrase fits: only the
  volumes under the chosen root and its `/boot` are.
- **ZFS snapshots** are started as a clone `<BE>_<snapshot>`, with the child
  datasets and the separate `/boot` of the same snapshot. The original and the
  default stay. A separate `/boot` without that snapshot means no kernel.
- **btrfs snapshots** are started as they are, with `rootflags=subvol=`.
  Read-only ones are marked: not every system comes up on them.
- **LVM snapshots** cannot be started: OpenWrt has no `dm-snapshot`. A group
  that contains snapshots or thin pools is no obstacle for its normal volumes.
- **btrfs on several devices** starts only if all of them are unlocked LUKS
  volumes.

## Systems that are not encrypted

They start, too: ZFS without encryption, and ext4, xfs, f2fs, btrfs or LVM without
LUKS, with `/boot` on the root, on a partition of its own or on the ESP. A LUKS
root with an open `/boot`, the usual result of a distribution's installer, belongs
here as well: its kernel can be replaced by anyone with the disk.

- **By hand**: directly, if the disks hold nothing encrypted; otherwise through
  the row "Systems that are not encrypted". They are marked in the list.
- **Automatically**: only with `clevis.decrypt=no` in the options. On a machine
  that also has LUKS volumes `owrt.auto_root` must name the system.

Nothing is sealed for them, and a choice is not remembered: with several, set
`owrt.auto_root` or `owrt.auto_bootfs`. For one machine with both kinds, give
each its own `rEFInd` entry. Until the operator asks for them, their filesystems
are not mounted at all.

## Systems on LUKS and LVM

`zbm-start` hands over to `/libexec/zbm-block-boot` when `owrt.auto_root` is set,
when the disks hold LUKS and no ZFS pool, or when no pool holds a chosen system
and one on LUKS was chosen.

1. activate LVM, open every LUKS2 volume whose seal the TPM opens, activate LVM
   again (this covers LUKS on LVM, LVM on LUKS, and both)
2. look for a system on what was opened: `/etc`, `/boot` or the `/boot` of its
   `/etc/fstab`; ext4, xfs, f2fs, btrfs with all its
   subvolumes
3. command line from `/etc/kernel/cmdline`, else `/etc/default/grub`
4. `kexec`; mappings closed and the seal closed before it

The target's initramfs opens the disk once more by itself, see
[build-and-install.md](build-and-install.md#target-system-on-luks).

## Why target OS updates do not force a new manual unlock

The measured gate is the OpenWrt boot runtime, not the target kernel or target
`initramfs/initrd` stored inside the encrypted root.

Practical consequence:

- updating the target system may replace `vmlinuz`, `initramfs`, or embedded
  target-side decryption content
- automatic boot can continue to work without a new manual password entry
- a new manual reseal is needed only when the measured OpenWrt runtime or its
  trusted boot context changes

## Read-only and read-write policy

The normal boot path stays read-only as much as possible.

Writes happen only after the operator entered the passphrase: the seal, its
state and, if agreed, `/etc/kernel/cmdline`. With `clevis.store=zfs` the pool is
writable only for that moment.

## Naming of `efi` and `vfat` JWE storage

The `zfs` backend naturally stores properties on the current encryption root,
so multiple encrypted roots do not collide there.

For the `efi` and `vfat` backends, the current implementation now derives a
storage tag from the active encryption root by replacing non
`[A-Za-z0-9_.-]` characters with `_`.

Example:

- encryption root: `rpool/ROOT/ubuntu`
- tag: `rpool_ROOT_ubuntu`

That tag is then used in the stored object names:

- `efi`: `ClevisJWE_<tag>`, `ClevisJWE_<tag>_state`
- `vfat`: `Clevis.<tag>.JWE`, `Clevis.<tag>.JWE_state`

Read path compatibility is preserved:

- dataset-specific names are tried first
- legacy generic names are still accepted as fallback
