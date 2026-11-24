// SPDX-License-Identifier: GPL-2.0-only
/* Local review tests: real PTP register/unregister, no physical hardware. */
#include <kunit/test.h>
#include <linux/completion.h>
#include <linux/kthread.h>
#include <linux/module.h>
#include <linux/ptp_clock_kernel.h>
#include "ptp_private.h"

struct cleanup_test {
	struct ptp_clock_info info;
	struct ptp_pin_desc pins[4];
	struct ptp_clock *clock;
	struct kunit *test;
	u32 active;
	u32 shared;
	u32 off_seen;
	bool pps_off;
	int absent;
	struct completion armed, release, removed;
	bool runtime;
	atomic_t callbacks;
	struct device_attribute *attr;
	const char *store_buf;
	ssize_t store_ret;
};

static int cleanup_gettime(struct ptp_clock_info *info, struct timespec64 *ts)
{
	*ts = (struct timespec64){};
	return 0;
}

static int cleanup_settime(struct ptp_clock_info *info,
			   const struct timespec64 *ts)
{
	return 0;
}

static int cleanup_verify(struct ptp_clock_info *info, unsigned int pin,
			  enum ptp_pin_function func, unsigned int channel)
{
	return 0;
}

static int cleanup_enable(struct ptp_clock_info *info,
			  struct ptp_clock_request *req, int on)
{
	struct cleanup_test *ctx = container_of(info, struct cleanup_test, info);
	u32 bit;

	if (ctx->runtime) {
		lockdep_assert_held(&ctx->clock->pincfg_mux);
		KUNIT_EXPECT_TRUE(ctx->test, mutex_is_locked(&ctx->clock->pincfg_mux));
		atomic_inc(&ctx->callbacks);
		return 0;
	}
	if (!on) {
		KUNIT_EXPECT_TRUE(ctx->test, ctx->clock->clock.zombie);
		lockdep_assert_held(&ctx->clock->pincfg_mux);
	}
	switch (req->type) {
	case PTP_CLK_REQ_EXTTS:
		if (!on)
			ctx->off_seen |= BIT(req->extts.index);
		if (req->extts.index == ctx->absent)
			return -ENXIO;
		bit = BIT(req->extts.index);
		if (on)
			ctx->active |= bit;
		else
			ctx->active &= ~bit;
		if (req->extts.index != 5)
			return 0;
		bit = 1;
		break;
	case PTP_CLK_REQ_PPS:
		if (!on)
			ctx->pps_off = true;
		bit = 2;
		break;
	default:
		return -EOPNOTSUPP;
	}
	if (on)
		ctx->shared |= bit;
	else
		ctx->shared &= ~bit;
	return 0;
}

static struct cleanup_test *cleanup_init(struct kunit *test, unsigned int npins)
{
	struct cleanup_test *ctx;
	int i;

	ctx = kunit_kzalloc(test, sizeof(*ctx), GFP_KERNEL);
	if (!ctx)
		return NULL;
	ctx->test = test;
	ctx->absent = -1;
	ctx->info = (struct ptp_clock_info) {
		.owner = THIS_MODULE,
		.name = "cleanup-review",
		.max_adj = 1000,
		.gettime64 = cleanup_gettime,
		.settime64 = cleanup_settime,
		.enable = cleanup_enable,
		.verify = cleanup_verify,
		.n_ext_ts = 6,
		.n_per_out = 1,
		.n_pins = npins,
		.pin_config = ctx->pins,
		.pps = 1,
	};
	for (i = 0; i < ARRAY_SIZE(ctx->pins); i++) {
		snprintf(ctx->pins[i].name, sizeof(ctx->pins[i].name), "sma%d", i);
		ctx->pins[i].index = i;
	}
	init_completion(&ctx->armed);
	init_completion(&ctx->release);
	init_completion(&ctx->removed);
	ctx->clock = ptp_clock_register(&ctx->info, NULL);
	if (IS_ERR(ctx->clock))
		return NULL;
	return ctx;
}

static int cleanup_sysfs_worker(void *arg)
{
	struct cleanup_test *ctx = arg;

	complete(&ctx->armed);
	ctx->store_ret = ctx->attr->store(&ctx->clock->dev, ctx->attr,
					ctx->store_buf, strlen(ctx->store_buf));
	complete(&ctx->removed);
	return 0;
}

static void cleanup_sysfs_test(struct kunit *test, const char *name,
			       const char *buf)
{
	struct cleanup_test *ctx = cleanup_init(test, 4);
	struct task_struct *worker;
	unsigned long done;
	int i, j;

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	for (i = 0; ptp_groups[i]; i++) {
		for (j = 0; ptp_groups[i]->attrs[j]; j++) {
			struct attribute *attr = ptp_groups[i]->attrs[j];

			if (!strcmp(attr->name, name))
				ctx->attr = container_of(attr, struct device_attribute, attr);
		}
	}
	if (!ctx->attr || !ctx->attr->store) {
		KUNIT_FAIL(test, "missing real sysfs store %s", name);
		ptp_clock_unregister(ctx->clock);
		return;
	}
	ctx->runtime = true;
	ctx->store_buf = buf;
	atomic_set(&ctx->callbacks, 0);
	mutex_lock(&ctx->clock->pincfg_mux);
	worker = kthread_run(cleanup_sysfs_worker, ctx, "ptp-review-sysfs");
	if (IS_ERR(worker)) {
		mutex_unlock(&ctx->clock->pincfg_mux);
		ctx->runtime = false;
		ptp_clock_unregister(ctx->clock);
		KUNIT_FAIL(test, "sysfs thread creation failed");
		return;
	}
	get_task_struct(worker);
	wait_for_completion(&ctx->armed);
	done = wait_for_completion_timeout(&ctx->removed, msecs_to_jiffies(20));
	KUNIT_EXPECT_EQ(test, done, 0UL);
	KUNIT_EXPECT_EQ(test, atomic_read(&ctx->callbacks), 0);
	mutex_unlock(&ctx->clock->pincfg_mux);
	if (!done)
		wait_for_completion(&ctx->removed);
	kthread_stop(worker);
	put_task_struct(worker);
	KUNIT_EXPECT_EQ(test, ctx->store_ret, (ssize_t)strlen(buf));
	KUNIT_EXPECT_EQ(test, atomic_read(&ctx->callbacks), 1);
	ctx->runtime = false;
	ptp_clock_unregister(ctx->clock);
}

static void cleanup_extts_sysfs_test(struct kunit *test)
{
	cleanup_sysfs_test(test, "extts_enable", "5 1");
}

static void cleanup_pps_sysfs_test(struct kunit *test)
{
	cleanup_sysfs_test(test, "pps_enable", "1");
}

static void cleanup_period_sysfs_test(struct kunit *test)
{
	cleanup_sysfs_test(test, "period", "0 0 0 1 0");
}

static void cleanup_arm(struct cleanup_test *ctx)
{
	struct ptp_clock_request rq = { .type = PTP_CLK_REQ_EXTTS };
	int i;

	for (i = 0; i < 6; i++) {
		if (i == ctx->absent)
			continue;
		rq.extts.index = i;
		KUNIT_EXPECT_EQ(ctx->test, cleanup_enable(&ctx->info, &rq, 1), 0);
	}
	rq.type = PTP_CLK_REQ_PPS;
	KUNIT_EXPECT_EQ(ctx->test, cleanup_enable(&ctx->info, &rq, 1), 0);
}

static void cleanup_expect_off(struct cleanup_test *ctx)
{
	KUNIT_EXPECT_EQ(ctx->test, ctx->active, 0U);
	KUNIT_EXPECT_EQ(ctx->test, ctx->shared, 0U);
	KUNIT_EXPECT_EQ(ctx->test, ctx->off_seen, 63U);
	KUNIT_EXPECT_TRUE(ctx->test, ctx->pps_off);
}

static void cleanup_unassigned_test(struct kunit *test)
{
	struct cleanup_test *ctx = cleanup_init(test, 4);

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	cleanup_arm(ctx);
	KUNIT_EXPECT_EQ(test, ptp_clock_unregister(ctx->clock), 0);
	cleanup_expect_off(ctx);
	for (int i = 0; i < 4; i++)
		KUNIT_EXPECT_EQ(test, ctx->pins[i].func, PTP_PF_NONE);
}

static void cleanup_four_pins_test(struct kunit *test)
{
	struct cleanup_test *ctx = cleanup_init(test, 4);

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	for (int i = 0; i < 4; i++) {
		ctx->pins[i].func = PTP_PF_EXTTS;
		ctx->pins[i].chan = i;
	}
	cleanup_arm(ctx);
	KUNIT_EXPECT_EQ(test, ptp_clock_unregister(ctx->clock), 0);
	cleanup_expect_off(ctx);
}

static void cleanup_zero_pins_test(struct kunit *test)
{
	struct cleanup_test *ctx = cleanup_init(test, 0);

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	cleanup_arm(ctx);
	KUNIT_EXPECT_EQ(test, ptp_clock_unregister(ctx->clock), 0);
	cleanup_expect_off(ctx);
}

static void cleanup_absent_channel_test(struct kunit *test)
{
	struct cleanup_test *ctx = cleanup_init(test, 4);

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	ctx->absent = 2;
	cleanup_arm(ctx);
	KUNIT_EXPECT_EQ(test, ptp_clock_unregister(ctx->clock), 0);
	cleanup_expect_off(ctx);
}

static int cleanup_inflight(void *arg)
{
	struct cleanup_test *ctx = arg;

	/* Same rwsem/pincfg lock nesting as an active POSIX PTP ioctl. */
	down_read(&ctx->clock->clock.rwsem);
	mutex_lock(&ctx->clock->pincfg_mux);
	complete(&ctx->armed);
	wait_for_completion(&ctx->release);
	cleanup_arm(ctx);
	mutex_unlock(&ctx->clock->pincfg_mux);
	up_read(&ctx->clock->clock.rwsem);
	return 0;
}

static int cleanup_remove(void *arg)
{
	struct cleanup_test *ctx = arg;

	ptp_clock_unregister(ctx->clock);
	complete(&ctx->removed);
	return 0;
}

static void cleanup_inflight_test(struct kunit *test)
{
	struct cleanup_test *ctx = cleanup_init(test, 4);
	struct task_struct *enable, *remove;
	unsigned long done;

	KUNIT_ASSERT_NOT_NULL(test, ctx);
	enable = kthread_run(cleanup_inflight, ctx, "ptp-review-enable");
	if (IS_ERR(enable)) {
		ptp_clock_unregister(ctx->clock);
		KUNIT_FAIL(test, "enable thread creation failed");
		return;
	}
	get_task_struct(enable);
	wait_for_completion(&ctx->armed);
	remove = kthread_run(cleanup_remove, ctx, "ptp-review-remove");
	if (IS_ERR(remove)) {
		complete(&ctx->release);
		kthread_stop(enable);
		put_task_struct(enable);
		ptp_clock_unregister(ctx->clock);
		KUNIT_FAIL(test, "remove thread creation failed");
		return;
	}
	get_task_struct(remove);
	done = wait_for_completion_timeout(&ctx->removed, msecs_to_jiffies(20));
	KUNIT_EXPECT_EQ(test, done, 0UL);
	complete(&ctx->release);
	kthread_stop(enable);
	put_task_struct(enable);
	if (!done)
		wait_for_completion(&ctx->removed);
	kthread_stop(remove);
	put_task_struct(remove);
	cleanup_expect_off(ctx);
}

static struct kunit_case cleanup_cases[] = {
	KUNIT_CASE(cleanup_unassigned_test),
	KUNIT_CASE(cleanup_four_pins_test),
	KUNIT_CASE(cleanup_zero_pins_test),
	KUNIT_CASE(cleanup_absent_channel_test),
	KUNIT_CASE(cleanup_inflight_test),
	KUNIT_CASE(cleanup_extts_sysfs_test),
	KUNIT_CASE(cleanup_pps_sysfs_test),
	KUNIT_CASE(cleanup_period_sysfs_test),
	{}
};

static struct kunit_suite cleanup_suite = {
	.name = "ptp-cleanup-review",
	.test_cases = cleanup_cases,
};
kunit_test_suite(cleanup_suite);
MODULE_LICENSE("GPL");
