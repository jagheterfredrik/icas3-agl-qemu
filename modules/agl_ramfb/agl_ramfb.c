// SPDX-License-Identifier: GPL-2.0
/*
 * fbdev driver for QEMU's ramfb display, for the ICAS3 AGL 4.4 kernel.
 *
 * The framebuffer lives in a no-map reserved-memory region described by a
 * "qemu,agl-ramfb" DT node (added by run.sh):
 *
 *   agl-ramfb { compatible = "qemu,agl-ramfb"; reg = <hi lo hi lo>;
 *               width = <w>; height = <h>; };
 *
 * At probe time the region is handed to QEMU by writing the "etc/ramfb"
 * fw_cfg file (via the fw_cfg DMA interface), then registered as /dev/fb0
 * (XRGB8888). No PCI and no struct device/platform_device field access, so
 * the module only depends on the stable fbdev API.
 */
#include <linux/module.h>
#include <linux/kernel.h>
#include <linux/fb.h>
#include <linux/io.h>
#include <linux/of.h>
#include <linux/of_address.h>
#include <linux/slab.h>
#include <linux/delay.h>

#define FW_CFG_FILE_DIR		0x19
#define FW_CFG_DMA_CTL_ERROR	0x01
#define FW_CFG_DMA_CTL_SELECT	0x08
#define FW_CFG_DMA_CTL_WRITE	0x10

#define DRM_FORMAT_XRGB8888	0x34325258	/* 'XR24' */

struct fw_cfg_dma {
	__be32 control;
	__be32 length;
	__be64 address;
} __packed;

struct ramfb_cfg {
	__be64 addr;
	__be32 fourcc;
	__be32 flags;
	__be32 width;
	__be32 height;
	__be32 stride;
} __packed;

static void __iomem *fwcfg;
static struct fb_info *info;
static u32 pseudo_palette[16];

static void fwcfg_select(u16 key)
{
	iowrite16be(key, fwcfg + 8);
}

static void fwcfg_read(void *buf, size_t len)
{
	u8 *p = buf;

	while (len--)
		*p++ = ioread8(fwcfg);
}

static int fwcfg_find(const char *name, u16 *select)
{
	__be32 count;
	u32 i, n;
	struct {
		__be32 size;
		__be16 select;
		__be16 reserved;
		char name[56];
	} __packed f;

	fwcfg_select(FW_CFG_FILE_DIR);
	fwcfg_read(&count, sizeof(count));
	n = be32_to_cpu(count);
	for (i = 0; i < n; i++) {
		fwcfg_read(&f, sizeof(f));
		if (!strncmp(f.name, name, sizeof(f.name))) {
			*select = be16_to_cpu(f.select);
			return 0;
		}
	}
	return -ENOENT;
}

static int fwcfg_dma_write(u16 select, void *data, u32 len)
{
	struct fw_cfg_dma *dma;
	phys_addr_t pa;
	int i, ret = -ETIMEDOUT;

	/* kmalloc memory is physically contiguous and in the linear map */
	dma = kzalloc(sizeof(*dma) + len, GFP_KERNEL);
	if (!dma)
		return -ENOMEM;
	memcpy(dma + 1, data, len);
	dma->control = cpu_to_be32(((u32)select << 16) |
				   FW_CFG_DMA_CTL_SELECT | FW_CFG_DMA_CTL_WRITE);
	dma->length = cpu_to_be32(len);
	dma->address = cpu_to_be64(virt_to_phys(dma + 1));
	pa = virt_to_phys(dma);

	wmb();
	iowrite32be(upper_32_bits(pa), fwcfg + 16);
	iowrite32be(lower_32_bits(pa), fwcfg + 20);

	for (i = 0; i < 1000; i++) {
		u32 ctl = be32_to_cpu(READ_ONCE(dma->control));

		if (ctl & FW_CFG_DMA_CTL_ERROR) {
			ret = -EIO;
			break;
		}
		if (!ctl) {
			ret = 0;
			break;
		}
		udelay(10);
	}
	kfree(dma);
	return ret;
}

static int agl_ramfb_setcolreg(unsigned regno, unsigned red, unsigned green,
			       unsigned blue, unsigned transp,
			       struct fb_info *fbi)
{
	if (regno >= 16)
		return -EINVAL;
	pseudo_palette[regno] = ((red & 0xff00) << 8) | (green & 0xff00) |
				((blue & 0xff00) >> 8);
	return 0;
}

static struct fb_ops agl_ramfb_ops = {
	.owner		= THIS_MODULE,
	.fb_setcolreg	= agl_ramfb_setcolreg,
};

static int __init agl_ramfb_init(void)
{
	struct device_node *np, *fw;
	struct resource res, fwres;
	struct ramfb_cfg cfg;
	u32 width, height, stride;
	u16 select;
	int ret;

	np = of_find_compatible_node(NULL, NULL, "qemu,agl-ramfb");
	if (!np)
		return -ENODEV;
	if (of_address_to_resource(np, 0, &res) ||
	    of_property_read_u32(np, "width", &width) ||
	    of_property_read_u32(np, "height", &height)) {
		of_node_put(np);
		return -EINVAL;
	}
	of_node_put(np);
	stride = width * 4;
	if ((u64)stride * height > resource_size(&res))
		return -ENOSPC;

	fw = of_find_compatible_node(NULL, NULL, "qemu,fw-cfg-mmio");
	if (!fw || of_address_to_resource(fw, 0, &fwres))
		return -ENODEV;
	of_node_put(fw);
	fwcfg = ioremap(fwres.start, resource_size(&fwres));
	if (!fwcfg)
		return -ENOMEM;

	ret = fwcfg_find("etc/ramfb", &select);
	if (ret) {
		pr_err("agl_ramfb: no etc/ramfb in fw_cfg (add -device ramfb)\n");
		goto err_unmap;
	}

	info = framebuffer_alloc(0, NULL);
	if (!info) {
		ret = -ENOMEM;
		goto err_unmap;
	}

	info->screen_base = ioremap_wc(res.start, resource_size(&res));
	if (!info->screen_base) {
		ret = -ENOMEM;
		goto err_release;
	}
	memset_io(info->screen_base, 0, stride * height);

	strlcpy(info->fix.id, "agl_ramfb", sizeof(info->fix.id));
	info->fix.type = FB_TYPE_PACKED_PIXELS;
	info->fix.visual = FB_VISUAL_TRUECOLOR;
	info->fix.smem_start = res.start;
	info->fix.smem_len = PAGE_ALIGN(stride * height);
	info->fix.line_length = stride;
	info->fix.accel = FB_ACCEL_NONE;

	info->var.xres = info->var.xres_virtual = width;
	info->var.yres = info->var.yres_virtual = height;
	info->var.bits_per_pixel = 32;
	info->var.red.offset = 16;
	info->var.red.length = 8;
	info->var.green.offset = 8;
	info->var.green.length = 8;
	info->var.blue.offset = 0;
	info->var.blue.length = 8;
	info->var.activate = FB_ACTIVATE_NOW;
	info->var.height = info->var.width = -1;
	info->var.vmode = FB_VMODE_NONINTERLACED;
	info->var.pixclock = 10000000 / width * 1000 / height;	/* ~60Hz-ish, informational */

	info->fbops = &agl_ramfb_ops;
	info->flags = FBINFO_DEFAULT;
	info->pseudo_palette = pseudo_palette;
	info->screen_size = info->fix.smem_len;

	cfg.addr = cpu_to_be64(res.start);
	cfg.fourcc = cpu_to_be32(DRM_FORMAT_XRGB8888);
	cfg.flags = 0;
	cfg.width = cpu_to_be32(width);
	cfg.height = cpu_to_be32(height);
	cfg.stride = cpu_to_be32(stride);
	ret = fwcfg_dma_write(select, &cfg, sizeof(cfg));
	if (ret) {
		pr_err("agl_ramfb: fw_cfg DMA write failed: %d\n", ret);
		goto err_iounmap;
	}

	ret = register_framebuffer(info);
	if (ret)
		goto err_iounmap;

	pr_info("agl_ramfb: fb%d %ux%u XRGB8888 at %pa\n",
		info->node, width, height, &res.start);
	return 0;

err_iounmap:
	iounmap(info->screen_base);
err_release:
	framebuffer_release(info);
err_unmap:
	iounmap(fwcfg);
	return ret;
}

static void __exit agl_ramfb_exit(void)
{
	unregister_framebuffer(info);
	iounmap(info->screen_base);
	framebuffer_release(info);
	iounmap(fwcfg);
}

module_init(agl_ramfb_init);
module_exit(agl_ramfb_exit);
MODULE_LICENSE("GPL");
MODULE_DESCRIPTION("QEMU ramfb fbdev driver for the ICAS3 AGL guest");
