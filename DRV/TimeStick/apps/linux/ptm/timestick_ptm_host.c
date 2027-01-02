// SPDX-License-Identifier: GPL-2.0-only
/* ISPCS Time Stick V3 USB PTM. Observe xHCI without claiming its PCI
 * function, USB interfaces or endpoints. No arbitrary register API. */
#include <linux/module.h>
#include <linux/pci.h>
#include <linux/usb.h>
#include <linux/etherdevice.h>
#include <linux/pm_runtime.h>
#include <linux/delay.h>
#include <linux/ktime.h>
#include <linux/workqueue.h>
#include <linux/random.h>
#if __has_include(<linux/unaligned.h>)
#include <linux/unaligned.h>
#else
#include <asm/unaligned.h>
#endif
#include "policy.h"

#define FRAME_MASK 0x3fffU
static_assert((GEN1_OFF ^ GEN1_ON) == BIT(11));

struct controller {
	struct list_head list;
	struct pci_dev *pci;
	void __iomem *mf, *gen1;
	unsigned int users, gen1_users;
	bool changed;
};

struct attachment {
	struct list_head list;
	struct usb_device *usb;
	struct controller *host;
	unsigned int generation;
	bool gen1;
};

/* One work item owns the lists. Only clock readers race the worker. */
static LIST_HEAD(hosts);
static LIST_HEAD(sticks);
static DEFINE_MUTEX(guard);
static atomic_t retries = ATOMIC_INIT(0);
static void scan(struct work_struct *unused);
static DECLARE_DELAYED_WORK(scan_work, scan);

static bool active(struct pci_dev *p)
{
	return p->current_state == PCI_D0 && pci_device_is_present(p) &&
	       p->dev.driver && !strcmp(p->dev.driver->name, "xhci_hcd");
}

static bool candidate(struct usb_device *u)
{
	u16 version = le16_to_cpu(u->descriptor.bcdDevice);

	return u->parent && u->parent == u->bus->root_hub &&
	       (u->speed == USB_SPEED_SUPER || u->speed == USB_SPEED_SUPER_PLUS) &&
	       le16_to_cpu(u->descriptor.idVendor) == 0x0b95 &&
	       le16_to_cpu(u->descriptor.idProduct) == 0x1790 &&
	       (version == 0x0500 || version == 0x0581) &&
	       dev_is_pci(u->bus->controller);
}

static bool profile(struct usb_device *u)
{
	struct usb_host_config *c = u->actconfig;
	int i;

	if (!c || u->state != USB_STATE_CONFIGURED || !serial_ok(u->serial))
		return false;
	for (i = 0; i < c->desc.bNumInterfaces; ++i) {
		struct usb_interface *intf = c->interface[i];
		struct usb_interface_descriptor *d;

		if (!intf || !intf->cur_altsetting)
			continue;
		d = &intf->cur_altsetting->desc;
		if (supported_profile(le16_to_cpu(u->descriptor.bcdDevice),
				      c->desc.bConfigurationValue,
				      d->bInterfaceClass, d->bInterfaceSubClass))
			return true;
	}
	return false;
}

/* A shared ASIX VID/PID alone never authorizes controller changes. */
static int snapshot(struct usb_device *u, u8 *s)
{
	int err = usb_control_msg_recv(u, 0, 0xf3,
			USB_DIR_IN | USB_TYPE_VENDOR | USB_RECIP_DEVICE,
			0, 0, s, SNAPSHOT_BYTES, 600, GFP_KERNEL);

	if (err)
		return err;
	if (!recognized_snapshot(s) || !is_valid_ether_addr(s + 64))
		return -ENODEV;
	return 0;
}

static int enable_gen1(struct controller *c)
{
	u32 val = readl(c->gen1);

	if ((val != GEN1_OFF && val != GEN1_ON) || readl(c->gen1) != val)
		return -EINVAL;
	if (val == GEN1_OFF) {
		writel(GEN1_ON, c->gen1);
		c->changed = true;
		if (readl(c->gen1) != GEN1_ON)
			return -EIO;
		dev_info(&c->pci->dev, "Time Stick PTM enabled, %08x to %08x\n",
			 val, GEN1_ON);
	}
	return 0;
}

static void drop_host(struct controller *c, bool gen1)
{
	struct pci_dev *p = c->pci;

	if (gen1 && !--c->gen1_users && c->changed) {
		device_lock(&p->dev);
		if (active(p) && readl(c->gen1) == GEN1_ON) {
			writel(GEN1_OFF, c->gen1);
			if (readl(c->gen1) == GEN1_OFF)
				dev_info(&p->dev, "Time Stick PTM original setting restored\n");
			else
				dev_err(&p->dev, "Time Stick PTM restore failed\n");
		} else {
			dev_warn(&p->dev, "Time Stick PTM controller changed, skipping restore\n");
		}
		c->changed = false;
		device_unlock(&p->dev);
	}
	if (--c->users)
		return;
	list_del(&c->list);
	if (c->gen1)
		pci_iounmap(p, c->gen1);
	pci_iounmap(p, c->mf);
	pm_runtime_put(&p->dev);
	pci_dev_put(p);
	kfree(c);
}

/* Only the standard xHCI runtime clock is mapped on native responders. */
static struct controller *get_host(struct pci_dev *p, bool gen1)
{
	struct controller *c;
	void __iomem *cap;
	u32 header, runtime;
	resource_size_t size = pci_resource_len(p, 0);
	int err;

	if (p->class != PCI_CLASS_SERIAL_USB_XHCI ||
	    !(pci_resource_flags(p, 0) & IORESOURCE_MEM) ||
	    !pci_resource_start(p, 0) || size < 0x100 || size > 0x100000)
		return ERR_PTR(-ENODEV);
	list_for_each_entry(c, &hosts, list)
		if (c->pci == p)
			goto found;
	c = kzalloc(sizeof(*c), GFP_KERNEL);
	if (!c)
		return ERR_PTR(-ENOMEM);
	err = pm_runtime_resume_and_get(&p->dev);
	if (err < 0)
		goto free;
	err = -ENODEV;
	device_lock(&p->dev);
	if (!active(p))
		goto fail;
	cap = pci_iomap_range(p, 0, 0, 0x20);
	if (!cap)
		goto fail;
	header = readl(cap);
	runtime = readl(cap + 0x18) & ~31U;
	pci_iounmap(p, cap);
	if ((header & 255) < 0x20 || (header >> 16) < 0x100 ||
	    (header >> 16) > 0x120 || runtime < 0x20 || runtime > size - 4)
		goto fail;
	c->mf = pci_iomap_range(p, 0, runtime, 4);
	if (!c->mf)
		goto fail;
	c->pci = pci_dev_get(p);
	device_unlock(&p->dev);
	list_add(&c->list, &hosts);
found:
	++c->users;
	if (gen1) {
		++c->gen1_users;
		device_lock(&p->dev);
		if (!c->gen1)
			c->gen1 = pci_iomap_range(p, 0, GEN1_REG, 4);
		err = c->gen1 && active(p) ? enable_gen1(c) : -ENODEV;
		device_unlock(&p->dev);
		if (err) {
			drop_host(c, true);
			return ERR_PTR(err);
		}
	}
	return c;
fail:
	device_unlock(&p->dev);
	pm_runtime_put(&p->dev);
free:
	kfree(c);
	return ERR_PTR(err);
}

static struct attachment *lookup(struct usb_device *u)
{
	struct attachment *a;
	list_for_each_entry(a, &sticks, list)
		if (a->usb == u)
			return a;
	return NULL;
}

/* Only a fresh transition bracketed by CLOCK_MONOTONIC is returned. */
static ssize_t ispcs_ptm_show(struct device *dev, struct device_attribute *attr, char *buf)
{
	struct usb_device *u = to_usb_device(dev);
	struct attachment *a;
	struct controller *c;
	u64 lo, next_lo, hi, deadline;
	u32 frame, next;
	ssize_t result = -ENODEV;

	mutex_lock(&guard);
	a = lookup(u);
	if (!a || READ_ONCE(u->state) != USB_STATE_CONFIGURED)
		goto out;
	c = a->host;
	result = -EAGAIN;
	if (!device_trylock(&c->pci->dev))
		goto out;
	if (!active(c->pci) || (a->gen1 && readl(c->gen1) != GEN1_ON)) {
		result = -ENODEV;
		goto unlock;
	}
	lo = ktime_get_ns();
	deadline = lo + 500000;
	frame = readl(c->mf) & FRAME_MASK;
	do {
		cpu_relax();
		next_lo = ktime_get_ns();
		next = readl(c->mf) & FRAME_MASK;
		hi = ktime_get_ns();
		if (hi > deadline)
			break;
		if (next != frame) {
			if (next == ((frame + 1) & FRAME_MASK) && hi - lo <= 10000)
				result = sysfs_emit(buf, "1 %s %u %s %u %u %llu %llu %s\n",
					u->serial, u->devnum, pci_name(c->pci), a->generation,
					next, lo, hi, a->gen1 ? "intel-gen1" : "native");
			break;
		}
		lo = next_lo;
	} while (hi < deadline);
unlock:
	device_unlock(&c->pci->dev);
out:
	mutex_unlock(&guard);
	return result;
}
static DEVICE_ATTR_ADMIN_RO(ispcs_ptm);

static int calibrate(struct usb_device *u, u8 *s)
{
	u32 before = get_unaligned_le32(s + 12);
	u32 good = get_unaligned_le32(s + 16);
	int err, i;

	if (calibrated_snapshot(s))
		return 0;
	err = usb_control_msg_send(u, 0, USB_REQ_SET_FEATURE, USB_RECIP_DEVICE,
				   53, 0, NULL, 0, 900, GFP_KERNEL);
	if (err)
		return err;
	for (i = 0; i < 8; ++i) {
		msleep(40);
		err = snapshot(u, s);
		if (err)
			return err;
		if (calibrated_snapshot(s) &&
		    get_unaligned_le32(s + 12) != before &&
		    get_unaligned_le32(s + 16) != good)
			return 0;
	}
	return -ETIMEDOUT;
}

/* Callback runs in a sleepable work item, never during device enumeration. */
static int attach(struct usb_device *u, void *unused)
{
	struct attachment *a;
	struct controller *c;
	struct pci_dev *p;
	u8 s[SNAPSHOT_BYTES];
	bool gen1;
	int err;

	if (!candidate(u) || lookup(u) || !usb_trylock_device(u))
		return 0;
	if (!profile(u) || snapshot(u, s))
		goto done;
	p = to_pci_dev(u->bus->controller);
	gen1 = intel_gen1(p->vendor, p->device, p->revision, pci_resource_len(p, 0),
			  u->speed == USB_SPEED_SUPER);
	/* Never guess a vendor register on a different xHCI model. A standard
	 * responder must complete LDM before we even map its runtime clock. */
	if (!gen1 && calibrate(u, s))
		goto done;
	a = kzalloc(sizeof(*a), GFP_KERNEL);
	if (!a)
		goto done;
	c = get_host(p, gen1);
	if (IS_ERR(c)) {
		dev_dbg(&u->dev, "PTM controller rejected: %ld\n", PTR_ERR(c));
		goto free;
	}
	if (gen1 && calibrate(u, s))
		goto drop;
	if (u->state != USB_STATE_CONFIGURED)
		goto drop;
	a->usb = usb_get_dev(u);
	a->host = c;
	a->gen1 = gen1;
	a->generation = get_random_u32();
	mutex_lock(&guard);
	list_add(&a->list, &sticks);
	mutex_unlock(&guard);
	err = device_create_file(&u->dev, &dev_attr_ispcs_ptm);
	if (err) {
		mutex_lock(&guard);
		list_del(&a->list);
		mutex_unlock(&guard);
		usb_put_dev(u);
		goto drop;
	}
	dev_info(&u->dev, "Time Stick PTM calibrated on %s (%s), generation %u\n",
		 pci_name(p), gen1 ? "Intel Gen1" : "native", a->generation);
	goto done;
drop:
	drop_host(c, gen1);
free:
	kfree(a);
done:
	usb_unlock_device(u);
	return 0;
}

static void prune(bool all)
{
	struct attachment *a, *next;
	list_for_each_entry_safe(a, next, &sticks, list) {
		if (!all && READ_ONCE(a->usb->state) != USB_STATE_NOTATTACHED)
			continue;
		if (device_is_registered(&a->usb->dev))
			device_remove_file(&a->usb->dev, &dev_attr_ispcs_ptm);
		mutex_lock(&guard);
		list_del(&a->list);
		mutex_unlock(&guard);
		drop_host(a->host, a->gen1);
		usb_put_dev(a->usb);
		kfree(a);
	}
}

static void scan(struct work_struct *unused)
{
	prune(false);
	usb_for_each_dev(NULL, attach);
	if (atomic_dec_if_positive(&retries) > 0)
		schedule_delayed_work(&scan_work, HZ);
}

static void rescan(void)
{
	atomic_set(&retries, 4);
	mod_delayed_work(system_wq, &scan_work, msecs_to_jiffies(200));
}

static int notify(struct notifier_block *n, unsigned long event, void *ptr)
{
	if ((event == USB_DEVICE_ADD || event == USB_DEVICE_REMOVE) && candidate(ptr))
		rescan();
	return NOTIFY_OK;
}
static struct notifier_block usb_events = { .notifier_call = notify };

static int __init ptm_init(void)
{
	usb_register_notify(&usb_events);
	rescan();
	return 0;
}

static void __exit ptm_exit(void)
{
	usb_unregister_notify(&usb_events);
	cancel_delayed_work_sync(&scan_work);
	prune(true);
}

module_init(ptm_init);
module_exit(ptm_exit);
MODULE_LICENSE("GPL");
MODULE_VERSION("2.0.0");
MODULE_DESCRIPTION("ISPCS Time Stick V3 USB PTM host clock");
