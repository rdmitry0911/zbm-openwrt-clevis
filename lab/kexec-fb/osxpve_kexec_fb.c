// SPDX-License-Identifier: GPL-2.0
/*
 * osxpve_kexec_fb — give a kernel started with kexec the firmware framebuffer.
 *
 * On arm64 the EFI stub passes the GOP framebuffer to the kernel in the
 * LINUX_EFI_PRIMARY_DISPLAY_TABLE configuration table (EFI ACPI reclaim
 * memory, kept across kexec), and the kernel zeroes that table once it has
 * copied it (efi-init.c, init_primary_display). A kernel started with kexec
 * then finds an empty table: no efifb earlycon, no simpledrm, no console.
 * This module writes the running kernel's primary display back into the
 * table, so the next kernel gets the same framebuffer. Load it right before
 * kexec, and only while the firmware framebuffer is still being scanned out
 * (no display driver has taken the display over).
 *
 * osx-over-proxmox (Snapdragon X2 laptops: ZFSBootMenu/OpenWrt -> kexec -> PVE).
 */
#include <linux/module.h>
#include <linux/efi.h>
#include <linux/io.h>
#include <linux/of.h>
#include <linux/screen_info.h>
#include <linux/sysfb.h>
#include <asm/cacheflush.h>
#include <linux/libnvdimm.h>

static int __init kexec_fb_init(void)
{
	const struct screen_info *si = &sysfb_primary_display.screen;
	efi_guid_t guid = LINUX_EFI_PRIMARY_DISPLAY_TABLE_GUID;
	efi_system_table_64_t *st;
	efi_config_table_64_t *ct;
	struct sysfb_display_info *dpy;
	struct device_node *chosen;
	u64 systab = 0, table = 0, tables;
	u32 n, i;

	if (si->orig_video_isVGA != VIDEO_TYPE_EFI) {
		pr_err("osxpve_kexec_fb: this kernel has no EFI framebuffer\n");
		return -ENODEV;
	}
	chosen = of_find_node_by_path("/chosen");
	if (!chosen || of_property_read_u64(chosen, "linux,uefi-system-table", &systab) || !systab) {
		of_node_put(chosen);
		pr_err("osxpve_kexec_fb: no linux,uefi-system-table in /chosen\n");
		return -ENODEV;
	}
	of_node_put(chosen);

	st = memremap(systab, sizeof(*st), MEMREMAP_WB);
	if (!st)
		return -ENOMEM;
	n = st->nr_tables;
	tables = st->tables;
	memunmap(st);
	if (!n || n > 256 || !tables) {
		pr_err("osxpve_kexec_fb: bad EFI system table (%u tables at %#llx)\n", n, tables);
		return -EINVAL;
	}
	ct = memremap(tables, n * sizeof(*ct), MEMREMAP_WB);
	if (!ct)
		return -ENOMEM;
	for (i = 0; i < n; i++)
		if (!efi_guidcmp(ct[i].guid, guid))
			table = ct[i].table;
	memunmap(ct);
	if (!table) {
		pr_err("osxpve_kexec_fb: no primary display configuration table\n");
		return -ENOENT;
	}

	dpy = memremap(table, sizeof(*dpy), MEMREMAP_WB);
	if (!dpy)
		return -ENOMEM;
	pr_info("osxpve_kexec_fb: table at %#llx had isVGA %u base %#x; writing %ux%u fb at %#llx\n",
		table, dpy->screen.orig_video_isVGA, dpy->screen.lfb_base,
		si->lfb_width, si->lfb_height,
		(u64)si->lfb_base | ((si->capabilities & VIDEO_CAPABILITY_64BIT_BASE) ?
				     (u64)si->ext_lfb_base << 32 : 0));
	*dpy = sysfb_primary_display;
#ifdef CONFIG_ARCH_HAS_PMEM_API
	arch_wb_cache_pmem(dpy, sizeof(*dpy));
#endif
	memunmap(dpy);
	return 0;
}

static void __exit kexec_fb_exit(void)
{
}

module_init(kexec_fb_init);
module_exit(kexec_fb_exit);
MODULE_DESCRIPTION("Give a kexec'd kernel the EFI framebuffer (rewrite the primary display table)");
MODULE_LICENSE("GPL");
