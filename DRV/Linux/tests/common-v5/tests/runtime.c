// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <pthread.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/types.h>

typedef uint32_t u32;
#define __iomem
#define container_of(p, t, m) ((t *)((char *)(p) - offsetof(t, m)))
#define ERESTARTSYS 512
#define CAP_SYS_TIME 25
#define OCP_REQ_TIMESTAMP 1U
#define OCP_REQ_PPS 2U
enum { PTP_CLK_REQ_EXTTS, PTP_CLK_REQ_PPS, PTP_CLK_REQ_PEROUT };
struct ptp_clock_request {
	int type;
	struct { unsigned int index; } extts;
	struct {
		unsigned int index;
		struct { long long sec; unsigned int nsec; } start, period;
	} perout;
};
struct ptp_clock_info {
	unsigned int n_ext_ts, n_per_out;
	int (*enable)(struct ptp_clock_info *, struct ptp_clock_request *, int);
};
struct ptp_clock { struct ptp_clock_info *info; pthread_mutex_t pincfg_mux; };
struct device { struct ptp_clock *clock; };
struct device_attribute { int unused; };
struct ts_reg { u32 enable, intr_mask, intr; };
struct ptp_ocp_ext_src;
struct ptp_ocp {
	struct ptp_clock_info ptp_info;
	u32 pps_req_map;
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
static struct ptp_ocp bp;
static struct ptp_clock clock_dev;
static struct device dev = { &clock_dev };
static struct ts_reg regs;
static pthread_mutex_t gate = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t changed = PTHREAD_COND_INITIALIZER;
static bool paused, released, second_waiting, use_pause, permissions = true;
static bool interrupt_lock, require_lock;
static unsigned int callbacks, drains;
static _Thread_local int actor;
static _Thread_local bool held;

static void flag(bool *p)
{
	pthread_mutex_lock(&gate);
	*p = true;
	pthread_cond_broadcast(&changed);
	pthread_mutex_unlock(&gate);
}
static void wait_flag(bool *p)
{
	pthread_mutex_lock(&gate);
	while (!*p)
		pthread_cond_wait(&changed, &gate);
	pthread_mutex_unlock(&gate);
}
static int mutex_lock_interruptible(pthread_mutex_t *p)
{
	if (interrupt_lock)
		return -EINTR;
	if (actor == 2)
		flag(&second_waiting);
	assert(!pthread_mutex_lock(p));
	held = true;
	return 0;
}
static void mutex_unlock(pthread_mutex_t *p)
{
	held = false;
	assert(!pthread_mutex_unlock(p));
}
struct scope { pthread_mutex_t *lock; bool once; };
static struct scope acquire(pthread_mutex_t *p)
{
	if (mutex_lock_interruptible(p))
		return (struct scope){};
	return (struct scope){p, true};
}
static void release(struct scope *s) { if (s->lock) mutex_unlock(s->lock); }
#define scoped_cond_guard(kind, fail, p) \
	for (struct scope s __attribute__((cleanup(release))) = acquire(p);;) \
		if (!s.lock) { fail; } else
static void *dev_get_drvdata(struct device *d) { return d->clock; }
static bool capable(int cap) { return permissions; }
static void iowrite32(u32 value, u32 *p) { *p = value; }
static u32 ioread32(u32 *p) { return *p; }
static int pci_irq_vector(void *pdev, int vector)
{
	if (actor == 1 && use_pause) {
		flag(&paused);
		wait_flag(&released);
	}
	return vector;
}
static void synchronize_irq(int vector) { assert(vector > 0); drains++; }
static int ptp_ocp_signal_from_perout(struct ptp_ocp *p, u32 req, void *perout)
{
	return -EOPNOTSUPP;
}
#include "runtime.inc"

static int checked_enable(struct ptp_clock_info *info, struct ptp_clock_request *req, int on)
{
	if (require_lock)
		assert(held);
	callbacks++;
	return ptp_ocp_enable(info, req, on);
}
struct operation { int who, kind; bool on; ssize_t result; };
static void *operation(void *arg)
{
	struct operation *op = arg;
	actor = op->who;
	if (op->kind == 0)
		op->result = extts_enable_store(&dev, NULL, op->on ? "5 1" : "5 0", 3);
	else if (op->kind == 1)
		op->result = pps_enable_store(&dev, NULL, op->on ? "1" : "0", 1);
	else
		op->result = ptp_enable_pps(&clock_dev, op->on);
	return NULL;
}
static void run_race(int first, int second, bool old)
{
	struct operation a = {1, first, false, -1}, b = {2, second, true, -1};
	pthread_t ta, tb;
	memset(&regs, 0, sizeof(regs));
	bp.pps_req_map = 0;
	paused = released = second_waiting = false;
	use_pause = true;
	assert(!pthread_create(&ta, NULL, operation, &a));
	wait_flag(&paused);
	assert(!pthread_create(&tb, NULL, operation, &b));
	if (old) {
		assert(!pthread_join(tb, NULL));
		assert(bp.pps_req_map && regs.enable);
	} else {
		wait_flag(&second_waiting);
		assert(pthread_mutex_trylock(&clock_dev.pincfg_mux) == EBUSY);
	}
	flag(&released);
	assert(!pthread_join(ta, NULL));
	if (!old)
		assert(!pthread_join(tb, NULL));
	assert(a.result == (first == 0 ? 3 : first == 1 ? 1 : 0));
	assert(b.result == (second == 0 ? 3 : second == 1 ? 1 : 0));
	printf("map=%u hardware=%u interrupt-mask=%u\n", bp.pps_req_map, regs.enable, regs.intr_mask);
	fflush(stdout);
	assert(bp.pps_req_map && regs.enable && regs.intr_mask);
	use_pause = false;
}
int main(int argc, char **argv)
{
	bool old = argc > 1 && !strcmp(argv[1], "old");
	struct ptp_ocp_ext_info info = {ptp_ocp_ts_enable};
	struct ptp_ocp_ext_src ext = {&regs, &bp, 32, &info};
	bp.pps = &ext;
	bp.ptp_info = (struct ptp_clock_info){6, 1, checked_enable};
	clock_dev.info = &bp.ptp_info;
	assert(!pthread_mutex_init(&clock_dev.pincfg_mux, NULL));
	require_lock = !old;
	run_race(0, 2, old);
	run_race(1, 2, old);
	run_race(2, 0, old);
	run_race(2, 1, old);
	actor = 0;
	assert(period_store(&dev, NULL, "0 0 0 1 0", 9) == 9);
	assert(extts_enable_store(&dev, NULL, "bad", 3) == -EINVAL);
	assert(extts_enable_store(&dev, NULL, "6 1", 3) == -EINVAL);
	assert(period_store(&dev, NULL, "1 0 0 1 0", 9) == -EINVAL);
	permissions = false;
	assert(pps_enable_store(&dev, NULL, "1", 1) == -EPERM);
	permissions = true;
	unsigned int before = callbacks;
	interrupt_lock = true;
	assert(extts_enable_store(&dev, NULL, "5 1", 3) == -ERESTARTSYS);
	assert(pps_enable_store(&dev, NULL, "1", 1) == -ERESTARTSYS);
	assert(period_store(&dev, NULL, "0 0 0 1 0", 9) == -ERESTARTSYS);
	assert(callbacks == before);
	interrupt_lock = false;
	assert(extts_enable_store(&dev, NULL, "0 1", 3) == -ENXIO);
	assert(!pthread_mutex_trylock(&clock_dev.pincfg_mux));
	pthread_mutex_unlock(&clock_dev.pincfg_mux);
	assert(!pthread_mutex_destroy(&clock_dev.pincfg_mux));
	puts("PASS: four controlled runtime interleavings; all three sysfs callbacks locked; error/permission/interruption paths");
	return 0;
}
