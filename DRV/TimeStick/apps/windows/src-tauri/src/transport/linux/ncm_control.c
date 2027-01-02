/* Device-recipient EP0 only. Leave both network interfaces bound to cdc_ncm. */
#include <stdint.h>
#include <sys/ioctl.h>
#include <linux/usbdevice_fs.h>
int ispcs_ncm_control(int fd, uint8_t *bytes, int write_timing) {
    struct usbdevfs_ctrltransfer ctrl = {
        .bRequestType = write_timing ? 0x40 : 0xc0,
        .bRequest = write_timing ? 0x5e : 0x5d,
        .wValue = 0x484e, .wIndex = 0x5453,
        .wLength = write_timing ? 32 : 24, .timeout = 1000, .data = bytes,
    };
    return ioctl(fd, USBDEVFS_CONTROL, &ctrl);
}
