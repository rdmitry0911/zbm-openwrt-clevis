# Kernel command line options

This page lists the `kcl` parameters currently consumed by the package.

The current validated path reads them from `rEFInd`. When the OpenWrt image is
named with a `vmlinuz-` prefix, `rEFInd` applies the adjacent
`refind_linux.conf`; manual `menuentry` options in `refind.conf` are also
supported.

## Parsing and quoting

Rules:

- keep the final `options` string on one logical line
- values with spaces must be quoted for `rEFInd`
- when a value itself needs quotes inside `options`, double the quotes

Example for an SSH key:

```conf
owrt.ssh_pubkey=""ssh-ed25519 AAAAC3... comment""
```

## Boot and clevis policy

### `clevis.decrypt`

- Alias: `owrt.clevis_decrypt`
- Values: `yes`, `no`
- Default: `yes`
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: enables the `clevis`-based automatic unlock path. With `no` nothing is
  unlocked automatically; only then an unencrypted system may start without an
  operator, see [architecture.md](architecture.md#systems-that-are-not-encrypted)

This is a global enable switch, not a dataset wildcard. When it is `yes`, the
hook will handle only:

- the encryption root of `owrt.auto_bootfs` or current `BOOTFS`
- encryption roots explicitly marked with a local
  `latchset.clevis:decrypt=yes` property

Other locked encryption roots are skipped without falling through to the normal
password prompt during this Clevis-controlled boot path. This prevents unrelated
pools from asking for reseal or passphrases while the selected boot environment
is being recovered.

### `clevis.store`

- Alias: `owrt.clevis_store`
- Values: `zfs`, `efi`, `vfat`
- Default: where a seal already exists (`zfs`, then `efi`), then `vfat` if
  `clevis.file_location` is set, else `zfs`
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: where the seal is stored for an encrypted ZFS root. For LUKS2 the
  seal is always in the LUKS header; this option does not apply.

Current backend naming behavior:

- `zfs`: properties are naturally scoped to the active encryption root
- `efi`: variable names are derived from the active encryption root
- `vfat`: file names are derived from the active encryption root

For `efi` and `vfat`, the active encryption-root name is sanitized by
replacing non `[A-Za-z0-9_.-]` characters with `_`.

### `clevis.file_location`

- Alias: `owrt.clevis_file_location`
- Value format: `DEVICE:SUBDIRECTORY`
- Example: `/dev/vdb1:/clevis`
- Default: for `clevis.store=vfat`, `./jwe` next to the loaded `vmlinuz-*`
  image, expressed as `DEVICE:/path/to/image-directory/jwe`
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: location of `JWE` files for the `vfat` backend

This is an override for `clevis.store=vfat`. If it is omitted,
`zbm-kcl-apply` uses `LoaderDevicePartUUID` to identify the ESP that loaded the
image and `LoaderImageIdentifier` to identify the loaded `vmlinuz-*` path, then
derives `DEVICE:<image-directory>/jwe`. If `LoaderImageIdentifier` is not
available, it falls back to the command-line `BOOT_IMAGE` value and finally to
the adjacent `refind_linux.conf` directory on the ESP.

### `clevis.pcr_ids`

- Alias: `owrt.clevis_pcr_ids`
- Value format: comma-separated PCR list
- Example: `1,4,5,7,9`
- Default: `1,4,5,7,9`
- Consumer: `zbm-kcl-apply`, `load_key` hook, `zbm-block-boot`
- Meaning: PCRs used when sealing. `0,2,4,7,9,12` are always added: firmware,
  its drivers (including the ones `rEFInd` loads), the boot loader and the UKI,
  the Secure Boot state, and the boot options with the initramfs.

PCR 9 and PCR 12 cover the `rEFInd` options: the kernel's EFI stub and
`systemd-stub` measure the command line there. Before every automatic unlock the
runtime checks that this really happened, by computing PCR 12 from
`/proc/cmdline`; see `clevis.allow_unmeasured_options`.

### `clevis.allow_unmeasured_options`

- Values: `yes`, `no`
- Default: `no`
- Consumer: `zbm-kcl-apply`, `load_key` hook, `zbm-block-boot`
- Meaning: `yes` allows a seal and an automatic unlock although the firmware
  does not measure the boot options

Without the measurement somebody with the disk could add an SSH key or
`owrt.ttylogin=0` to the options and the TPM would still release the key.
Leave it at `no` unless you accept exactly that. With `no` such a machine
still boots; it asks for the passphrase each time.

### `clevis.tag`

- Alias: `owrt.clevis_tag`
- Value format: a name; characters other than `A-Za-z0-9_.-` become `_`
- Example: `rpool/ROOT/pve-1`
- Default: empty (the seal is named after the encryption root)
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: names the seal: `ClevisJWE_<tag>` (efi store) or `Clevis.<tag>.JWE`
  (vfat store), and the generic `ClevisJWE` / `Clevis.JWE` copy is not written

Two boot entries that unlock the same pool (two systems side by side on one
encrypted pool, each with its own `rEFInd` entry and so its own PCR 4/9) need
seals of their own: without a tag both write `ClevisJWE_<encryption root>` and
the generic copy, and each reseal destroys the other entry's seal. An entry
with a tag reads its own seal first, then the generic one, then every other
`ClevisJWE_*`; a seal made for the other entry fails its PCR policy, which does
not count towards the TPM's dictionary-attack lockout.

### Command line of the target system

It is not a `kcl` option: it comes from inside the encrypted system, so that it
is as protected as the kernel itself.

- `/etc/kernel/cmdline`: the options on one or more lines, `#` starts a comment.
  For ZFS leave out `root=`, it is derived from the boot environment.
- LUKS/LVM without that file: `GRUB_CMDLINE_LINUX_DEFAULT` and
  `GRUB_CMDLINE_LINUX` of `/etc/default/grub`. `root=` is added if missing.
- ZFS without that file: `quiet loglevel=4`.

The ZFS properties `org.zfsbootmenu:commandline` and
`org.zfsbootmenu:rootprefix` are ignored: ZFS neither encrypts nor
authenticates properties, so anyone with the disk could set them. The first
manual start of an older installation offers to move the property's text into
the file (one key).

### `clevis.reseal_key_fwcfg`

- Alias: `owrt.clevis_reseal_key_fwcfg`
- Value format: QEMU fw_cfg item name
- Example: `opt/zbm/reseal-key`
- Default: empty
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: lab-only unattended reseal source for QEMU tests

When this is set, the hook reads the passphrase from
`/sys/firmware/qemu_fw_cfg/by_name/<value>/raw`, verifies it with
`zfs load-key -n`, and only then reseals the Clevis JWE for the current PCR
state. The passphrase itself is not placed on the kernel command line.

Do not use this as a normal production secret-delivery mechanism. It exists so
the QEMU e2e lab can perform the expected first-boot reseal after a UKI or
`rEFInd` option change, then verify the following cold boot without manual
input.

### `clevis.reseal_key_blockdev`

- Alias: `owrt.clevis_reseal_key_blockdev`
- Value format: block device path
- Example: `/dev/vdc`
- Default: empty
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: lab-only unattended reseal source for QEMU tests

When this is set, the hook reads the first small block from the device, strips
zero padding, verifies the resulting passphrase with `zfs load-key -n`, and
only then reseals the Clevis JWE for the current PCR state. The passphrase
itself is not placed on the kernel command line.

This is the default unattended reseal path used by
`lab/run-qemu-multigpu-zfs.sh` when `RESEAL_KEY_FILE` is set.

### `owrt.auto_root`

- Value format: `UUID=...`, `LABEL=...` or `/dev/VG/LV` of the root filesystem
- Default: empty
- Consumer: `zbm-kcl-apply`, `zbm-start`, `zbm-block-boot`
- Meaning: start a system from LUKS2 (LVM on LUKS, LUKS on LVM, or plain LUKS)
  and take this root filesystem

Several subvolumes with a system on one btrfs: add `,subvol=NAME`, for example
`UUID=...,subvol=@`. A snapshot is started automatically only if it is named here.

Without `owrt.auto_root` and `owrt.auto_bootfs` the disks decide, see
[Several systems](architecture.md#several-systems). In the manual start the named
system comes first, the others stay available.

### `owrt.auto_bootfs`

- Value format: ZFS dataset name
- Example: `rpool/ROOT/ubuntu_iu2exh`
- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: preferred boot environment and primary Clevis unlock target

When this is set, the Clevis hook treats the encryption root of this boot
environment as the primary automatic unlock/reseal target. Other encrypted
datasets are ignored unless they carry their own local
`latchset.clevis:decrypt=yes` property.

### `owrt.console_rotate`

- Alias: `owrt.fbcon_rotate`
- Values: `normal`, `right`, `inverted`, `left`, or numeric `0`, `1`, `2`, `3`
- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: rotates the OpenWrt framebuffer console by writing the normalized
  value into `/sys/class/graphics/fbcon/rotate_all` when available, falling
  back to `/sys/class/graphics/fbcon/rotate`

The named values map to Linux fbcon rotation values:

- `normal`: `0`
- `right`: `1`
- `inverted`: `2`
- `left`: `3`

### `owrt.target_console_rotate`

- Alias: `owrt.target_fbcon_rotate`
- Values: `normal`, `right`, `inverted`, `left`, or numeric `0`, `1`, `2`, `3`
- Default: empty
- Consumer: `zbm-kcl-apply`, donor `ZFSBootMenu` runtime
- Meaning: appends `fbcon=rotate:<value>` to the target Linux command line
  when donor `ZFSBootMenu` loads the selected kernel and `initramfs` with
  `kexec`

This does not move the target kernel or `initramfs` out of the encrypted ZFS
root. It only alters the command line used for the final handoff.

### `owrt.target_console_font`

- Alias: `owrt.target_fbcon_font`
- Value format: Linux `fbcon=font:` font name, for example `TER16x32`
- Default: empty
- Consumer: `zbm-kcl-apply`, donor `ZFSBootMenu` runtime
- Meaning: appends `fbcon=font:<value>` to the target Linux command line when
  donor `ZFSBootMenu` loads the selected kernel and `initramfs` with `kexec`

This depends on the target Linux kernel having the requested font built in.
Ubuntu's generic kernel on the current host includes `TER16x32`.

### `owrt.console_font`

- Alias: `owrt.fbcon_font`
- Values: `auto`, `largest`, `none`, a bundled font name such as `ter-v32b`,
  or an absolute `.psf` path
- Default: `auto`
- Consumer: `zbm-kcl-apply`
- Meaning: loads a Terminus console font for the OpenWrt framebuffer console

`auto` tries the bundled fonts from largest to smallest and keeps the largest
font that leaves at least 110 text columns. On a 3840px-wide framebuffer this
selects `ter-v32b.psf`, the largest bundled font. Use `largest` to force that
font regardless of console width.

### `owrt.target_fbcon_map`

- Value format: Linux `fbcon=map:` value
- Default: empty
- Consumer: `zbm-kcl-apply`, donor `ZFSBootMenu` runtime
- Meaning: appends `fbcon=map:<value>` to the target Linux command line

Use this when a multi-GPU system needs the Linux console bound to a specific
framebuffer after `kexec`.

### `owrt.target_kcl_append`

- Value format: quoted kernel command line fragment
- Default: empty
- Consumer: `zbm-kcl-apply`, donor `ZFSBootMenu` runtime
- Meaning: tokenizes and appends the supplied fragment to the target Linux
  command line after reading `/etc/kernel/cmdline` of the selected system

Example:

```conf
owrt.target_kcl_append=""console=tty0 console=ttyS0,115200n8 video=DP-1:1920x1080@60""
```

### `owrt.target_kcl_override`

- Value format: quoted full kernel command line
- Default: empty
- Consumer: `zbm-kcl-apply`, donor `ZFSBootMenu` runtime
- Meaning: replaces the command line from `/etc/kernel/cmdline` before
  donor `ZFSBootMenu` appends required values such as `spl_hostid`,
  `noresume`, and the optional target console parameters above

Use this only as a debug escape hatch. For the multi-GPU console case,
`owrt.target_kcl_append`, `owrt.target_console_rotate`, and
`owrt.target_fbcon_map` are narrower and safer.

## Access control

### `owrt.root_password_hash`

- Value format: full crypt hash
- Example: `$6$...`
- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: replaces the locked default `root` password with the supplied hash

Without this option, `root` remains locked in the static image.

### `owrt.ssh_pubkey`

- Value format: one public key line
- Example: `ssh-ed25519 AAAA... comment`
- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: appends the key to:
  - `/etc/dropbear/authorized_keys`
  - `/root/.ssh/authorized_keys`

The current parser strips a single pair of wrapping double quotes after `rEFInd`
parsing.

### `owrt.ttylogin`

- Values: `1`, `0`
- Default: `1`
- Consumer: `zbm-kcl-apply`, `/usr/libexec/login.sh`
- Meaning:
  - `1`: normal password login on `ttyS0`, `tty1`, `hvc0`
  - `0`: `login -f root` autologin on local console

`owrt.ttylogin=0` is insecure and should be treated as a debug-only mode.
Only `0`, `n`, `no`, `false` or `off` turn the login off; any other value keeps
it on, and it is on from the first console prompt (static `/etc/config/system`,
fail-closed `login.sh`), not only after `zbm-kcl-setup` has run.

### `owrt.autostart`

- Values: `y`, `n` (`yes/no`, `1/0`, `true/false`, and `on/off` are also accepted)
- Default: `y`
- Consumer: `zbm-kcl-apply`, `zbm-auto-boot`, `/etc/profile.d/zbm-autostart.sh`
- Meaning:
  - `y`: start the system automatically; if that is refused, the unlock screen
    opens right after the operator logs in
  - `n`: do nothing automatically; `zbm-start` opens the unlock screen

This does not bypass login. A login during the automatic start waits for it to
finish, up to two minutes.

## Host identity and notifications

### `owrt.host`

- Fallback alias: `clevis.host`
- Default: `openwrt-zbm`
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning:
  - sets OpenWrt hostname
  - provides a host label for notifications

### `clevis.CHAT_ID`

- Default: empty
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: Telegram chat ID used for auto-failure notifications

### `clevis.API_TOKEN`

- Default: empty
- Consumer: `zbm-kcl-apply`, `load_key` hook
- Meaning: Telegram bot token used for auto-failure notifications

One message is sent when the automatic start is refused: the host, what
changed since the last trusted start, and the `ssh` command to continue. The
same text appears on the consoles. Option values are never included.

## Networking

### `owrt.net_proto`

- Values: `dhcp`, `static`
- Default: `dhcp`
- Consumer: `zbm-kcl-apply`
- Meaning: primary wired OpenWrt `wan` network mode

### `owrt.net_ifname`

- Default: interface matched by `owrt.net_macaddr`, first wired Ethernet
  interface discovered at runtime, then `eth0` as fallback
- Consumer: `zbm-kcl-apply`
- Meaning: primary wired interface name for the generated OpenWrt `wan`
  interface

### `owrt.net_macaddr`

- Aliases: `owrt.wan_macaddr`
- Default: empty
- Consumer: `zbm-kcl-apply`, `zbm-network-up`
- Meaning: primary wired `wan` interface MAC address

When this option is set, the runtime selects the wired Ethernet interface with
the matching MAC address for `wan`. This is preferred over automatic
first-interface discovery and is useful on systems with multiple Ethernet
adapters whose `ethN` names can change across boots.

The parser accepts lower-case or upper-case colon-separated MAC addresses and
hyphen-separated MAC addresses.

The recovery image does not expose a `lan` interface or `br-lan` bridge. A
single wired adapter is still treated as `wan`; DHCP service is disabled on
both `wan` and `wwan`.

When both uplinks have IPv4 addresses, `zbm-network-up` also installs
source-based routing rules for the local OpenWrt runtime. This keeps SSH
replies sourced from the Wi-Fi address on `wwan` going back out through Wi-Fi
instead of following the primary Ethernet default route. No multi-WAN daemon is
required for this recovery behavior. The route refresh also runs from OpenWrt
`ifup`/`ifupdate` hotplug events for `wan` and `wwan`, so a late DHCP lease or
late Wi-Fi association updates the SSH return path after boot.

### `owrt.net_ipaddr`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: static IPv4 address

Used only when `owrt.net_proto=static`.

### `owrt.net_netmask`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: static netmask

Used only when `owrt.net_proto=static`.

### `owrt.net_gateway`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: static default gateway

Used only when `owrt.net_proto=static`.

### `owrt.net_dns`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: DNS list for static networking

The current parser accepts comma-separated or space-separated items.

## Wi-Fi

### `owrt.wifi_ssid`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: enables Wi-Fi client mode when set

If empty, generated Wi-Fi config stays disabled.

### `owrt.wifi_psk`

- Default: empty
- Consumer: `zbm-kcl-apply`
- Meaning: Wi-Fi PSK

### `owrt.wifi_device`

- Default: `radio0`
- Consumer: `zbm-kcl-apply`
- Meaning: OpenWrt `wifi-device` section name

### `owrt.wifi_ifname`

- Default: `wlan0`
- Consumer: `zbm-kcl-apply`, `zbm-network-up`
- Meaning: preferred STA interface name

If OpenWrt `netifd` does not create the STA interface, `zbm-network-up` uses
this name for its manual `iw phy ... interface add ... type managed` fallback.

### `owrt.wifi_encryption`

- Default: `psk2`
- Consumer: `zbm-kcl-apply`
- Meaning: OpenWrt Wi-Fi encryption mode

### `owrt.wifi_band`

- Default: `2g`
- Values: `2g`, `5g`, `6g`, `60g`
- Consumer: `zbm-kcl-apply`
- Meaning: OpenWrt radio band for the generated STA radio

### `owrt.wifi_channel`

- Default: `auto`
- Consumer: `zbm-kcl-apply`
- Meaning: OpenWrt radio channel

### `owrt.wifi_htmode`

- Default: `HT20`
- Consumer: `zbm-kcl-apply`
- Meaning: OpenWrt radio HT mode

### `owrt.wifi_country`

- Default: empty
- Consumer: `zbm-kcl-apply`, `zbm-network-up` fallback
- Meaning: optional regulatory country code for OpenWrt and manual
  `wpa_supplicant` fallback

## Common non-package kernel arguments

The validated lab also commonly used:

- `rd.shell=0`
- `console=tty0`
- `console=ttyS0,115200n8`
- `loglevel=8`
- `ignore_loglevel`

These are not package-specific policy keys. They influence the kernel,
initramfs, and console behavior rather than the package contract itself.
