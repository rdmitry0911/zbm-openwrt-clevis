# JWE backends

A seal is the key, encrypted by the TPM for the measured state of one trusted
start (a `JWE` in clevis format). Next to it lies the *state*: PCR values and
salted hashes of the boot options at that start. It only serves to tell the
operator what changed. It is not authenticated and never opens anything.

For ZFS there are three places, for LUKS2 the header itself. The per-PCR probes
(`..._1`, `..._4`, ...) of images up to 0.96 are removed at the next reseal.

## zfs

Location:

- ZFS user properties on the encryption root

Properties:

- `latchset.clevis:jwe`
- `latchset.clevis:state`

Behavior:

- normal boot path stays read-only
- on manual reseal, the pool is temporarily flipped `ro -> rw -> ro`
- the write happens only around the property update

Validated result:

- manual reseal succeeded
- next cold boot automatically reached Ubuntu

## efi

Location:

- EFI variables in `efivarfs`

Naming rule:

- derive a tag from the current encryption root
- replace non `[A-Za-z0-9_.-]` characters with `_`

Example:

- encryption root: `rpool/ROOT/ubuntu`
- tag: `rpool_ROOT_ubuntu`

Variable names for that example:

- `55555555-5555-5555-5555-555555555555-ClevisJWE_rpool_ROOT_ubuntu`
- `55555555-5555-5555-5555-555555555555-ClevisJWE_rpool_ROOT_ubuntu_state`

Compatibility:

- dataset-specific EFI variable names are tried first
- legacy generic `ClevisJWE*` EFI variables are still accepted as fallback

Requirements:

- `efivar` userspace
- `efivarfs.ko`
- persistent `OVMF_VARS.fd` in the QEMU lab

Validated result:

- manual reseal wrote the dataset-specific `ClevisJWE_<tag>*` EFI variables
- next cold boot automatically reached Ubuntu

## vfat

Location:

- files on a chosen FAT filesystem

Control parameter:

```text
clevis.file_location=DEVICE:SUBDIRECTORY
```

Validated lab example:

```text
clevis.file_location=/dev/vdb1:/clevis
```

Expected files:

- `Clevis.<tag>.JWE`
- `Clevis.<tag>.JWE_state`

Example for encryption root `rpool/ROOT/ubuntu`:

- `Clevis.rpool_ROOT_ubuntu.JWE`
- `Clevis.rpool_ROOT_ubuntu.JWE_state`

Compatibility:

- dataset-specific file names are tried first
- legacy generic `Clevis.JWE*` file names are still accepted as fallback
- manual reseal writes generic `Clevis.JWE*` files as a fallback for systems
  where several encryption roots share the same file-backed ZFS key location

Requirements:

- `vfat`
- `fat`
- `nls_cp437`
- `nls_iso8859_1`

Validated result:

- manual reseal created the files on the VFAT filesystem
- next cold boot automatically reached Ubuntu

## LUKS2 header

Location: two tokens on a key slot of their own

- `clevis`: the seal, in the format of `clevis luks bind`
- `zbm-state`: the state, and the value of `clevis.tag`

The key in that slot is random and carries a hash of the header's segments and
digests. A sealed key is accepted only for the header it was made for, so a
header rewritten to a weaker cipher is refused. A new trusted start adds the
new slot first and then removes the old one. Other slots, and tokens made by
`clevis luks bind`, are not touched.

LUKS1 is not sealed (it has no tokens): the passphrase is needed every time.
