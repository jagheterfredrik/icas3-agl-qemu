/*
 * Stand-in for Qualcomm's libgbm.so, used only by Weston under QEMU.
 *
 * The real library connects to the Adreno GPU (over HAB to the QNX host) when
 * it loads, and its GSL layer exit()s the process when that fails - before
 * Weston's fbdev/pixman path ever needs a GBM buffer. These are the symbols
 * weston and its plugins import; every call reports failure.
 * Built with -nostdlib so it doesn't depend on the guest's glibc version.
 */
#define NULLFN(name) void *name(void) { return 0; }
#define FAILFN(name) int name(void) { return -1; }

NULLFN(gbm_create_device)
NULLFN(gbm_bo_create)
NULLFN(gbm_bo_import)
NULLFN(gbm_buffer_get)
FAILFN(gbm_bo_get_fd)
FAILFN(gbm_perform)
int gbm_bo_get_format(void) { return 0; }
int gbm_bo_get_height(void) { return 0; }
int gbm_bo_get_width(void) { return 0; }
int gbm_bo_get_stride(void) { return 0; }
void gbm_bo_destroy(void) { }
void gbm_device_destroy(void) { }

/* Imported by Qualcomm's fbdev-backend.so but defined nowhere in the image
 * (its DRM-master helper); unused on the fbdev path. */
FAILFN(early_get_drm_master)
