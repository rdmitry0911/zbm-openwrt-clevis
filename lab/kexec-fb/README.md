# osxpve_kexec_fb: the firmware framebuffer for a kernel started by kexec

On arm64 the EFI stub hands the GOP framebuffer to the kernel in the
`LINUX_EFI_PRIMARY_DISPLAY_TABLE` configuration table, and the kernel zeroes
that table once it has read it. A kernel started by kexec from the loader then
finds no framebuffer: no simpledrm or efifb, no console until its own display
driver (msm on Snapdragon X2) takes the panel, and nothing on screen if it
hangs before that.

This module writes the running kernel's primary display back into the table.
The loader never changes the display mode (msm and dispcc are kept out), so
loading it at boot is enough: put the built `osxpve_kexec_fb.ko` into
`PVE_EXTRA_MODULES_DIR` and the image loads it with the other modules. Build it
against the image's kernel: `make -C /lib/modules/<release>/build M=$PWD`.
