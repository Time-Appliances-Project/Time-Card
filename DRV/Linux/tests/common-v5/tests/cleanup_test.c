/* SPDX-License-Identifier: GPL-2.0-only */
/* Actual source callbacks, modeled MMIO/IRQ/device lifetime and POSIX locks. */
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

typedef uint32_t u32;
#define __iomem
#define EXPORT_SYMBOL(x)
#define EXPORT_SYMBOL_GPL(x)
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define smp_load_acquire(p) (*(p))
#define WRITE_ONCE(p, v) ((p) = (v))
#define OCP_REQ_TIMESTAMP 1U
#define OCP_REQ_PPS 2U
enum ptp_pin_function { PTP_PF_NONE, PTP_PF_EXTTS, PTP_PF_PEROUT, PTP_PF_PHYSYNC };
enum { PTP_CLK_REQ_EXTTS, PTP_CLK_REQ_PPS, PTP_CLK_REQ_PEROUT };
struct ptp_clock_request {
	int type;
	struct { unsigned int index; } extts;
	struct { unsigned int index; struct { int sec, nsec; } period; } perout;
};
struct ptp_pin_desc { enum ptp_pin_function func; unsigned int chan; };
struct ptp_clock_info {
	unsigned int n_pins, n_ext_ts;
	bool pps;
	struct ptp_pin_desc *pin_config;
	int (*enable)(struct ptp_clock_info *, struct ptp_clock_request *, int);
};
struct device { int refs; bool alive; };
struct posix_clock {
	pthread_rwlock_t rwsem;
	bool zombie;
	struct device *dev;
	int cdev;
};
struct ptp_clock {
	struct ptp_clock_info *info;
	pthread_mutex_t pincfg_mux;
	struct device dev;
	struct posix_clock clock;
	int defunct, tsev_wq, aux_work;
	void *kworker, *pps_source;
};
struct ts_reg { u32 enable, intr_mask, intr; };
struct ptp_ocp_ext_src;
struct ptp_ocp {
	struct ptp_clock_info ptp_info;
	struct ptp_clock *ptp;
	u32 pps_req_map;
	bool wiwi, wiwi_timing_ready;
	void *pdev;
	struct ptp_ocp_ext_src *ts0, *ts1, *ts2, *ts3, *ts4, *pps;
	struct ptp_ocp_ext_src *signal_out[4];
};
struct ptp_ocp_ext_info { int (*enable)(void *, u32, bool); };
struct ptp_ocp_ext_src {
	struct ts_reg *mem;
	struct ptp_ocp *bp;
	int irq_vec;
	struct ptp_ocp_ext_info *info;
};
struct fixture {
	struct ptp_ocp bp;
	struct ptp_clock clock;
	struct ptp_pin_desc pins[4];
	struct ts_reg regs[6];
	struct ptp_ocp_ext_src ext[6];
	struct ptp_ocp_ext_info ext_info;
};
static struct fixture *current;
static bool wiwi_fixture;
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static bool pause_enable, entered_enable, allow_enable;
static bool pause_disable, entered_disable, allow_disable;
static bool write_attempted, stop_done, irq_active, sync_entered, allow_irq;
static bool interface_removed;
static int inject_late = -1;
static unsigned int syncs, writes, off_calls[6], pps_off;
static atomic_uint active_calls;
static _Thread_local bool ioctl_worker, unflushed, pin_locked;

static void signal_flag(bool *flag)
{
	assert(!pthread_mutex_lock(&gate));
	*flag = true;
	pthread_cond_broadcast(&changed);
	assert(!pthread_mutex_unlock(&gate));
}
static void wait_flag(bool *flag)
{
	assert(!pthread_mutex_lock(&gate));
	while (!*flag)
		pthread_cond_wait(&changed, &gate);
	assert(!pthread_mutex_unlock(&gate));
}
static void model_mutex_lock(pthread_mutex_t *lock)
{
	assert(!pthread_mutex_lock(lock));
	pin_locked = true;
}
static void model_mutex_unlock(pthread_mutex_t *lock)
{
	pin_locked = false;
	assert(!pthread_mutex_unlock(lock));
}
#define mutex_lock(p) model_mutex_lock(p)
#define mutex_unlock(p) model_mutex_unlock(p)
static void down_write(pthread_rwlock_t *lock)
{
	signal_flag(&write_attempted);
	assert(!pthread_rwlock_wrlock(lock));
}
static void up_write(pthread_rwlock_t *lock) { assert(!pthread_rwlock_unlock(lock)); }
static void iowrite32(u32 value, u32 *reg)
{
	if (ioctl_worker && value && pause_enable) {
		signal_flag(&entered_enable);
		wait_flag(&allow_enable);
	}
	*reg = value;
	writes++;
	unflushed = true;
}
static u32 ioread32(u32 *reg) { unflushed = false; return *reg; }
static int pci_irq_vector(void *pdev, int vector) { (void)pdev; return vector; }
static void synchronize_irq(int vector)
{
	assert(vector > 0 && !unflushed);
	if (ioctl_worker && pause_disable) {
		signal_flag(&entered_disable);
		wait_flag(&allow_disable);
	}
	assert(!pthread_mutex_lock(&gate));
	sync_entered = true;
	pthread_cond_broadcast(&changed);
	while (irq_active)
		pthread_cond_wait(&changed, &gate);
	syncs++;
	assert(!pthread_mutex_unlock(&gate));
}
static int ptp_ocp_signal_from_perout(struct ptp_ocp *bp, u32 req, void *p)
{
	(void)bp; (void)req; (void)p; return -EOPNOTSUPP;
}
static int ptp_ocp_enable(struct ptp_clock_info *, struct ptp_clock_request *, int);
static int request(struct fixture *f, unsigned int ch, bool pps, bool on);
static void cdev_device_del(int *cdev, struct device *dev)
{
	(void)cdev; (void)dev;
	interface_removed = true;
	/* An already-open fd may still enter until zombie is published. */
	if (inject_late >= 0) {
		int channel = inject_late;
		inject_late = -1;
		assert(!request(current, channel, false, true));
	}
}
static void get_device(struct device *dev) { assert(dev->alive); dev->refs++; }
static void put_device(struct device *dev)
{
	assert(dev->refs > 0);
	if (!--dev->refs)
		dev->alive = false;
}
static void ptp_vclock_remove_sysfs(struct ptp_clock *ptp) { (void)ptp; }
static bool ptp_vclock_in_use(struct ptp_clock *ptp) { (void)ptp; return false; }
static int unregister_vclock;
#define device_for_each_child(a, b, c) ((void)(a), (void)(b), (void)(c))
#define wake_up_interruptible(p) ((void)(p))
#define kthread_cancel_delayed_work_sync(p) ((void)(p))
#define kthread_destroy_worker(p) ((void)(p))
#define pps_unregister_source(p) ((void)(p))
#include "cleanup.inc"

static int enable_log(struct ptp_clock_info *info, struct ptp_clock_request *rq, int on)
{
	assert(current->clock.dev.alive);
	if (!on) {
		if (current->clock.clock.zombie)
			assert(!atomic_load(&active_calls));
		if (rq->type == PTP_CLK_REQ_EXTTS) {
			assert(rq->extts.index < info->n_ext_ts);
			off_calls[rq->extts.index]++;
		} else if (rq->type == PTP_CLK_REQ_PPS) {
			pps_off++;
		}
	}
	return ptp_ocp_enable(info, rq, on);
}
static void init(struct fixture *f)
{
	memset(f, 0, sizeof(*f));
	current = f;
	assert(!pthread_mutex_init(&f->clock.pincfg_mux, NULL));
	assert(!pthread_rwlock_init(&f->clock.clock.rwsem, NULL));
	f->clock.dev.refs = 1;
	f->clock.dev.alive = true;
	f->clock.clock.dev = &f->clock.dev;
	f->clock.info = &f->bp.ptp_info;
	f->bp.ptp = &f->clock;
	f->bp.wiwi = wiwi_fixture;
	f->bp.ptp_info = (struct ptp_clock_info){4, 6, true, f->pins, enable_log};
	f->bp.wiwi_timing_ready = true;
	f->ext_info.enable = ptp_ocp_ts_enable;
	for (int i = 0; i < 6; i++)
		f->ext[i] = (struct ptp_ocp_ext_src){&f->regs[i], &f->bp, i + 32, &f->ext_info};
	f->bp.ts0 = &f->ext[0]; f->bp.ts1 = &f->ext[1]; f->bp.ts2 = &f->ext[2];
	f->bp.ts3 = &f->ext[3]; f->bp.ts4 = &f->ext[4]; f->bp.pps = &f->ext[5];
	pause_enable = entered_enable = allow_enable = false;
	pause_disable = entered_disable = allow_disable = false;
	write_attempted = stop_done = irq_active = sync_entered = allow_irq = false;
	interface_removed = unflushed = false;
	syncs = writes = pps_off = 0;
	atomic_store(&active_calls, 0);
	memset(off_calls, 0, sizeof(off_calls));
	inject_late = -1;
}
static void finish(struct fixture *f)
{
	assert(!pthread_rwlock_destroy(&f->clock.clock.rwsem));
	assert(!pthread_mutex_destroy(&f->clock.pincfg_mux));
}
static int request(struct fixture *f, unsigned int ch, bool pps, bool on)
{
	struct ptp_clock_request rq = {.type = pps ? PTP_CLK_REQ_PPS : PTP_CLK_REQ_EXTTS};
	int ret;
	rq.extts.index = ch;
	assert(!pthread_rwlock_rdlock(&f->clock.clock.rwsem));
	if (f->clock.clock.zombie) {
		assert(!pthread_rwlock_unlock(&f->clock.clock.rwsem));
		return -ENODEV;
	}
	mutex_lock(&f->clock.pincfg_mux);
	atomic_fetch_add(&active_calls, 1);
	ret = f->bp.ptp_info.enable(&f->bp.ptp_info, &rq, on);
	atomic_fetch_sub(&active_calls, 1);
	mutex_unlock(&f->clock.pincfg_mux);
	assert(!pthread_rwlock_unlock(&f->clock.clock.rwsem));
	return ret;
}
static void check_off(struct fixture *f)
{
	for (int i = 0; i < 6; i++)
		assert(!f->regs[i].enable && !f->regs[i].intr_mask);
	assert(!f->bp.pps_req_map);
}
static void shared_pps(void)
{
	struct fixture f;
	for (int first = 0; first < 2; first++) {
		init(&f);
		assert(!request(&f, 5, first, true));
		unsigned int before = writes;
		assert(!request(&f, 5, first, true));
		assert(writes == before);
		assert(!request(&f, 5, !first, true));
		assert(writes == before && f.bp.pps_req_map == 3);
		assert(!request(&f, 5, first, false));
		assert(f.regs[5].enable && writes == before && !syncs);
		assert(!request(&f, 5, !first, false));
		assert(!f.regs[5].enable && !f.bp.pps_req_map && syncs == 1);
		before = writes;
		assert(!request(&f, 5, !first, false));
		assert(!f.regs[5].enable && !f.bp.pps_req_map && writes >= before);
		finish(&f);
	}
	puts("PASS: shared PPS/EXTTS, both subscription orders, duplicates, last-user drain");
}
static void *enable_worker(void *arg)
{
	ioctl_worker = true;
	assert(!request(arg, 5, false, true));
	return NULL;
}
static void *disable_worker(void *arg)
{
	ioctl_worker = true;
	assert(!request(arg, 5, false, false));
	return NULL;
}
static void *stop_worker(void *arg)
{
	struct fixture *f = arg;
	assert(!ptp_clock_unregister(&f->clock));
	signal_flag(&stop_done);
	return NULL;
}
static void *irq_worker(void *arg)
{
	struct fixture *f = arg;
	signal_flag(&irq_active);
	wait_flag(&allow_irq);
	assert(f->clock.dev.alive);
	assert(!pthread_mutex_lock(&gate));
	irq_active = false;
	pthread_cond_broadcast(&changed);
	assert(!pthread_mutex_unlock(&gate));
	return NULL;
}
static void join(pthread_t t) { assert(!pthread_join(t, NULL)); }
static void race_tests(void)
{
	struct fixture f;
	pthread_t op, stop, irq;
	/* Already-open fd rearms at cdev removal, before POSIX zombie. */
	for (int ch = 0; ch < 6; ch++) {
		init(&f);
		detach_disable(&f.bp);
		inject_late = ch;
		assert(!ptp_clock_unregister(&f.clock));
		check_off(&f);
		unsigned int before = writes;
		assert(request(&f, ch, false, true) == -ENODEV && writes == before);
		finish(&f);
	}
	/* POSIX write lock waits for an ioctl already inside enable. */
	init(&f);
	detach_disable(&f.bp);
	pause_enable = true;
	assert(!pthread_create(&op, NULL, enable_worker, &f));
	wait_flag(&entered_enable);
	assert(!pthread_create(&stop, NULL, stop_worker, &f));
	wait_flag(&write_attempted);
	assert(!stop_done && f.clock.dev.alive);
	signal_flag(&allow_enable);
	join(op); join(stop);
	check_off(&f);
	finish(&f);
	/* The driver's preliminary disable can race with an in-flight enable. */
	init(&f);
	pause_enable = true;
	assert(!pthread_create(&op, NULL, enable_worker, &f));
	wait_flag(&entered_enable);
	assert(f.bp.pps_req_map == OCP_REQ_TIMESTAMP);
	detach_disable(&f.bp);
#ifdef PRE_DISABLE
	assert(!f.bp.pps_req_map && !f.regs[5].enable);
#else
	assert(f.bp.pps_req_map == OCP_REQ_TIMESTAMP && !f.regs[5].enable);
#endif
	signal_flag(&allow_enable);
	join(op);
	assert(f.regs[5].enable);
	assert(!ptp_clock_unregister(&f.clock));
	check_off(&f);
	finish(&f);
	/* Empty PPS map does not bypass the active ioctl's IRQ drain. */
	init(&f);
	assert(!request(&f, 5, false, true));
	assert(!pthread_create(&irq, NULL, irq_worker, &f));
	wait_flag(&irq_active);
	pause_disable = true;
	assert(!pthread_create(&op, NULL, disable_worker, &f));
	wait_flag(&entered_disable);
	assert(!f.bp.pps_req_map && !f.regs[5].enable);
	assert(!pthread_create(&stop, NULL, stop_worker, &f));
	wait_flag(&write_attempted);
	assert(!stop_done && f.clock.dev.alive);
	signal_flag(&allow_disable);
	wait_flag(&sync_entered);
	signal_flag(&allow_irq);
	join(irq); join(op); join(stop);
	check_off(&f);
	finish(&f);
	/* Unregister itself drains an active IRQ before final device put. */
	init(&f);
	assert(!request(&f, 5, false, true));
	assert(!pthread_create(&irq, NULL, irq_worker, &f));
	wait_flag(&irq_active);
	assert(!pthread_create(&stop, NULL, stop_worker, &f));
	wait_flag(&sync_entered);
	assert(!stop_done && f.clock.dev.alive);
	signal_flag(&allow_irq);
	join(irq); join(stop);
	assert(!f.clock.dev.alive);
	check_off(&f);
	finish(&f);
	/* No subscription does not prove that the hardware source is idle. */
	init(&f);
	/* Model a prearmed source, not a sysfs call bypassing pincfg_mux. */
	f.regs[5].enable = 1;
	f.regs[5].intr_mask = 1;
	assert(!f.bp.pps_req_map);
	assert(!ptp_clock_unregister(&f.clock));
	check_off(&f);
	assert(syncs);
	finish(&f);
	puts("PASS: six late-arm cases; active enable/disable serialized; active IRQ drained before release");
}
static void run_suite(bool old)
{
	struct fixture f;
	shared_pps();
	/* Confirm the proposed bookkeeping works for an assigned channel. */
	for (int ch = 0; ch < 6; ch++) {
		init(&f);
		f.pins[0] = (struct ptp_pin_desc){PTP_PF_EXTTS, ch};
		assert(!request(&f, ch, false, true));
		assert(!ptp_clock_unregister(&f.clock));
		assert(!f.regs[ch].enable);
		finish(&f);
	}
	/* But no selection of four descriptors can represent six active channels. */
	init(&f);
	for (int ch = 0; ch < 6; ch++) {
		assert(!request(&f, ch, false, true));
		if (ch < 4)
			f.pins[ch] = (struct ptp_pin_desc){PTP_PF_EXTTS, ch};
	}
	assert(!request(&f, 5, true, true));
	struct ptp_pin_desc saved[4];
	memcpy(saved, f.pins, sizeof(saved));
	assert(!ptp_clock_unregister(&f.clock));
	assert(!memcmp(saved, f.pins, sizeof(saved)));
	if (old) {
		assert(f.regs[4].enable && f.regs[5].enable);
		assert(f.bp.pps_req_map == OCP_REQ_TIMESTAMP && !f.clock.dev.alive);
		puts("PASS: old control reproduced two enabled channels after release despite four pin assignments");
	} else {
		check_off(&f);
	}
	finish(&f);
	/* All pin functions NONE, zero pins, and channels with no resources. */
	for (int pins = 0; pins <= 4; pins += 4) {
		init(&f);
		f.bp.ptp_info.n_pins = pins;
		for (int ch = 0; ch < 6; ch++)
			assert(!request(&f, ch, false, true));
		assert(!request(&f, 5, true, true));
		assert(!ptp_clock_unregister(&f.clock));
		if (old) {
			for (int ch = 0; ch < 6; ch++) assert(f.regs[ch].enable);
		} else {
			check_off(&f);
			for (int ch = 0; ch < 6; ch++) assert(off_calls[ch] == 1);
			assert(pps_off == 1);
		}
		finish(&f);
	}
	if (old) return;
	init(&f);
	f.bp.ts0 = NULL;
	f.bp.ts4 = NULL;
	assert(!request(&f, 5, false, true));
	assert(!ptp_clock_unregister(&f.clock));
	check_off(&f);
	assert(off_calls[5] == 1 && pps_off == 1);
	finish(&f);
	init(&f);
	f.bp.ptp_info.n_ext_ts = 0;
	f.bp.ptp_info.n_pins = 0;
	f.bp.ptp_info.pps = false;
	f.bp.ptp_info.enable = NULL;
	assert(!ptp_clock_unregister(&f.clock));
	finish(&f);
	race_tests();
	puts("PASS: all six channels; unassigned/zero pins; pin state unchanged; absent channels; no-capability clock");
}

static void closed_gate_cleanup(void)
{
	struct fixture f;
	init(&f);
	f.bp.wiwi_timing_ready = false;
	for (int ch = 0; ch < 6; ch++)
		assert(request(&f, ch, false, true) == -EAGAIN);
	assert(request(&f, 5, true, true) == -EAGAIN);
	assert(!writes && !f.bp.pps_req_map);
	assert(!ptp_clock_unregister(&f.clock));
	check_off(&f);
	for (int ch = 0; ch < 6; ch++)
		assert(off_calls[ch] == 1);
	assert(pps_off == 1 && syncs == 7);
	finish(&f);
	puts("PASS: WiWi gate closed: all enables refused; all teardown disables drain");
}

int main(int argc, char **argv)
{
	bool old = argc == 2 && !strcmp(argv[1], "old");
	int modes = 1;
#ifdef HAVE_WIWI_READY
	modes = 2;
#endif
	for (int mode = 0; mode < modes; mode++) {
		wiwi_fixture = mode;
		run_suite(old);
		printf("PASS: cleanup suite board mode %s\n", mode ? "WiWi" : "legacy");
	}
	if (!old && modes == 2)
		closed_gate_cleanup();
	return 0;
}
