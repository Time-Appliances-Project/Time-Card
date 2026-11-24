/* SPDX-License-Identifier: GPL-2.0-only */
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <errno.h>
#include <sys/types.h>
#define sysfs_emit(b, ...) snprintf(b, 4096, __VA_ARGS__)
#define sysfs_emit_at(b, n, ...) snprintf((b) + (n), 4096 - (n), __VA_ARGS__)
typedef uint32_t u32;
typedef uint64_t u64;
#define __iomem
#define BIT(n) (1U << (n))
#define GENMASK(h, l) ((~0U << (l)) & (~0U >> (31 - (h))))
#define ARRAY_SIZE(a) (sizeof(a) / sizeof((a)[0]))
#define OCP_SMA_NUM 4
#define DPLL_PIN_TYPE_EXT 0
#define DPLL_PIN_CAPABILITIES_DIRECTION_CAN_CHANGE 1
#define spin_lock_irqsave(l, f) ((void)(f))
#define spin_unlock_irqrestore(l, f) ((void)(f))
#define dev_err(...) ((void)0)
#define hweight32(x) __builtin_popcount(x)
enum ptp_ocp_sma_mode { SMA_MODE_IN, SMA_MODE_OUT };
enum dpll_pin_direction { DPLL_PIN_DIRECTION_INPUT = 1,
	DPLL_PIN_DIRECTION_OUTPUT = 2 };
struct dpll_pin;
struct dpll_device { unsigned int id; void *priv; };
struct netlink_ext_ack {};
struct dpll_pin_frequency { u64 min, max; };
struct dpll_pin_properties {
	const char *board_label;
	int type, capabilities, freq_supported_num;
	const struct dpll_pin_frequency *freq_supported;
};
static const struct dpll_pin_frequency ptp_ocp_sma_freq[] = {
	{1, 1}, {10000000, 10000000}, {10000, 10000}, {77500, 77500}
};
struct dpll_pin { struct dpll_pin_properties prop; void *priv; };
struct ocp_selector { const char *name; u32 value; u64 frequency; };
struct ptp_ocp_sma_connector {
	enum ptp_ocp_sma_mode mode;
	bool fixed_fcn, fixed_dir, disabled;
	int default_fcn;
	struct dpll_pin_properties dpll_prop;
};
struct gpio_reg { u32 gpio1, gpio2; };
struct art_sma_reg { struct { u32 gpio; } map[4]; };
struct ptp_ocp;
struct ocp_sma_op {
	const struct ocp_selector *tbl[2];
	u32 (*get)(struct ptp_ocp *, int);
	int (*set_inputs)(struct ptp_ocp *, int, u32);
	int (*set_output)(struct ptp_ocp *, int, u32);
};
struct ptp_ocp {
	bool wiwi;
	struct ptp_ocp_sma_connector sma[4];
	struct gpio_reg *sma_map1, *sma_map2;
	struct art_sma_reg *art_sma;
	const struct ocp_sma_op *sma_op;
	struct { struct { char *name; } pin_config[4]; } ptp_info;
};
static unsigned writes;
static u32 last_value;
static void iowrite32(u32 v, u32 *p) { *p = v; writes++; }
static u32 ioread32(u32 *p) { return *p; }
static void __handle_signal_outputs(struct ptp_ocp *bp, u32 v) { (void)bp; (void)v; }
static void __handle_signal_inputs(struct ptp_ocp *bp, u32 v) { (void)bp; (void)v; }
#ifdef HAVE_WIWI_INIT
static const char *ptp_ocp_select_name_from_val(const struct ocp_selector *t, u32 v)
{
	for (; t->name; t++)
		if (t->value == v)
			return t->name;
	return NULL;
}
#endif
#pragma GCC diagnostic push
#pragma GCC diagnostic ignored "-Wunused-parameter"
#pragma GCC diagnostic ignored "-Wunused-function"
#pragma GCC diagnostic ignored "-Wuninitialized"
#include "sma.inc"
#pragma GCC diagnostic pop
static int capture_set(struct ptp_ocp *bp, int nr, u32 v)
{
	(void)bp; (void)nr; last_value = v; return 0;
}
static void check_frequency(struct ptp_ocp *bp, u64 hz)
{
	u64 got = UINT64_MAX;
	assert(!ptp_ocp_dpll_frequency_get(NULL, &bp->sma[0], NULL, bp, &got, NULL));
	assert(got == hz);
}

/* Exercise the actual DPLL core validation/get/compare/set sequence. */
struct dpll_pin_ops {
	__typeof__(&ptp_ocp_dpll_frequency_get) frequency_get;
	__typeof__(&ptp_ocp_dpll_frequency_set) frequency_set;
};
struct dpll_pin_ref { struct dpll_device *dpll; };
struct nlattr { u64 value; };
static struct dpll_pin_ref core_ref;
static const struct dpll_pin_ops core_ops = {
	ptp_ocp_dpll_frequency_get, ptp_ocp_dpll_frequency_set
};
#define nla_get_u64(a) ((a)->value)
#define NL_SET_ERR_MSG_ATTR(...) ((void)0)
#define NL_SET_ERR_MSG(...) ((void)0)
#define NL_SET_ERR_MSG_FMT(...) ((void)0)
#define dpll_pin_own_dpll_ref_first(p) ((void)(p), &core_ref)
#define dpll_device_registered(d) ((void)(d), true)
#define dpll_pin_ops(r) ((void)(r), &core_ops)
#define dpll_pin_on_dpll_priv(d, p) ((void)(d), (p)->priv)
#define dpll_priv(d) ((d)->priv)
#define __dpll_pin_change_ntf(p) ((void)(p))
#include "core.inc"
static int netlink_set(struct ptp_ocp *bp, int nr, u64 hz)
{
	struct dpll_device dev = {.priv = bp};
	struct dpll_pin pin = {.prop = {
		.freq_supported = ptp_ocp_sma_freq,
		.freq_supported_num = ARRAY_SIZE(ptp_ocp_sma_freq)}, .priv = &bp->sma[nr]};
	struct nlattr attr = {hz};
	core_ref.dpll = &dev;
	return dpll_pin_freq_set(&pin, &attr, NULL);
}

static void review_cases(const char *which)
{
	struct gpio_reg m1 = {0}, m2 = {0};
	struct ptp_ocp bp = {.sma_map1 = &m1, .sma_map2 = &m2};
	struct ocp_sma_op op = {.tbl = {ptp_ocp_sma_in, ptp_ocp_sma_out},
		.get = ptp_ocp_sma_fb_get, .set_inputs = ptp_ocp_sma_fb_set_inputs,
		.set_output = ptp_ocp_sma_fb_set_output};
	bp.sma_op = &op;
	if (!strcmp(which, "x1-direction")) {
		op.tbl[0] = ptp_ocp_adva_x1_sma_in;
		op.tbl[1] = ptp_ocp_adva_x1_sma_out;
		for (int nr = 0; nr < 4; nr++) {
			m1 = (struct gpio_reg){0}; m2 = (struct gpio_reg){0};
			memset(bp.sma, 0, sizeof(bp.sma));
			assert(!ptp_ocp_sma_store_val(&bp, 1, SMA_MODE_OUT, nr + 1));
			assert(!ptp_ocp_dpll_direction_set(NULL, &bp.sma[nr], NULL, &bp,
				DPLL_PIN_DIRECTION_INPUT, NULL));
			assert(bp.sma[nr].mode == SMA_MODE_IN && !bp.sma[nr].disabled);
			assert(ptp_ocp_sma_fb_get(&bp, nr + 1) == 0x8000);
			u64 got = UINT64_MAX;
			int ret = ptp_ocp_dpll_frequency_get(NULL, &bp.sma[nr], NULL, &bp, &got, NULL);
			printf("X1 SMA%d direction-set input: raw=0x8000 disabled=0 getter=%d\n", nr + 1, ret);
			fflush(stdout);
			assert(!ret && got == 0);
			assert(!netlink_set(&bp, nr, 1));
			assert(ptp_ocp_sma_fb_get(&bp, nr + 1) == 0x8001);
			assert(!ptp_ocp_dpll_frequency_get(NULL, &bp.sma[nr], NULL, &bp, &got, NULL));
			assert(got == 1);
		}
		puts("PASS: all four X1 pins, actual direction callback -> zero-frequency read -> DPLL core PPS recovery");
	} else if (!strcmp(which, "x1-disabled")) {
		op.tbl[0] = ptp_ocp_adva_x1_sma_in;
		op.tbl[1] = ptp_ocp_adva_x1_sma_out;
		for (int nr = 0; nr < 4; nr++) {
			assert(!ptp_ocp_sma_store_val(&bp, SMA_DISABLE, SMA_MODE_IN, nr + 1));
			assert(bp.sma[nr].disabled && !ptp_ocp_sma_fb_get(&bp, nr + 1));
			u64 value = UINT64_MAX;
			assert(!ptp_ocp_dpll_frequency_get(NULL, &bp.sma[nr], NULL, &bp, &value, NULL));
			assert(value == 0);
			assert(!netlink_set(&bp, nr, 1));
			assert(!bp.sma[nr].disabled && ptp_ocp_sma_fb_get(&bp, nr + 1) == 0x8001);
		}
		puts("PASS: disabled X1 reads 0 Hz and DPLL re-enables PPS on all four pins");
	} else if (!strcmp(which, "multi")) {
		const struct ocp_selector *inputs[] = {ptp_ocp_sma_in,
			ptp_ocp_adva_sma_in, ptp_ocp_adva_x1_sma_in};
		unsigned cases = 0;
		for (unsigned board = 0; board < ARRAY_SIZE(inputs); board++) {
			op.tbl[0] = inputs[board];
			bp.sma[0].mode = SMA_MODE_IN;
			m1.gpio1 = SMA_ENABLE | 0x0c;
			check_frequency(&bp, 0); /* TS1 + TS2: no known frequency */
			m1.gpio1 = SMA_ENABLE | 0x0d;
			check_frequency(&bp, 1); /* PPS1 plus timestamp consumers */
			u32 valid = 0;
			for (unsigned j = 0; inputs[board][j].name; j++)
				valid |= inputs[board][j].value & SMA_SELECT_MASK;
			for (u32 mask = 1; mask <= valid; mask++) {
				if (mask & ~valid) continue;
				u64 expected = 0;
				bool conflict = false;
				/* Expectations use protocol constants, not table frequencies. */
				if (mask & 3) expected = 1;
				if (mask & 0x10) {
					conflict |= expected && expected != 10000;
					expected = 10000;
				}
				if (mask & 0x20) {
					conflict |= expected && expected != 77500;
					expected = 77500;
				}
				m1.gpio1 = SMA_ENABLE | mask;
				check_frequency(&bp, conflict ? 0 : expected);
				cases++;
			}
			m1.gpio1 = SMA_ENABLE | 0x4001;
			check_frequency(&bp, 0); /* unknown destination, not a guess */
			/* A DPLL get/compare/set can recover a timestamp-only route. */
			m1.gpio1 = SMA_ENABLE | 0x0c;
			check_frequency(&bp, 0);
			assert(!netlink_set(&bp, 0, 1));
			check_frequency(&bp, 1);
		}
		bp.sma[0].mode = SMA_MODE_OUT;
		m2.gpio2 = SMA_ENABLE | 3;
		u64 value;
		assert(ptp_ocp_dpll_frequency_get(NULL, &bp.sma[0], NULL, &bp, &value, NULL) == -EINVAL);
		printf("PASS: %u FB/ADVA/X1 input masks; mixed frequencies, unknown bits, recovery, strict outputs\n", cases);
	} else if (!strcmp(which, "art")) {
		struct art_sma_reg art = { .map = {{0x001f0001}, {0x001f0001}, {0x001f0002}, {0x001f0002}} };
		bp.art_sma = &art;
		op.tbl[0] = ptp_ocp_art_sma_in; op.tbl[1] = ptp_ocp_art_sma_out;
		op.get = ptp_ocp_art_sma_get;
		op.set_inputs = op.set_output = ptp_ocp_art_sma_set;
		ptp_ocp_art_sma_init(&bp);
		check_frequency(&bp, 1);
		assert(!netlink_set(&bp, 0, 10000000));
		assert((art.map[0].gpio & 0xff) == 8);
		check_frequency(&bp, 10000000);
		assert(netlink_set(&bp, 0, 1000000) == -EINVAL);
		memset(bp.sma, 0, sizeof(bp.sma)); bp.art_sma = NULL;
		ptp_ocp_art_sma_init(&bp);
		assert(bp.sma[0].fixed_fcn);
		check_frequency(&bp, 10000000);
		puts("PASS: actual ART setters/readback and fixed-pin default use 10000000 Hz, not 1000000");
	} else if (!strcmp(which, "rebind") || !strcmp(which, "rebind-only")) {
		bool only_init = !strcmp(which, "rebind-only");
		for (int board = 0; board < 3; board++) {
			op.tbl[0] = board == 0 ? ptp_ocp_sma_in : board == 1 ? ptp_ocp_adva_sma_in : ptp_ocp_adva_x1_sma_in;
			for (unsigned states = 0; states < 81; states++) {
				unsigned n = states;
				unsigned state[4];
				m1 = (struct gpio_reg){0}; m2 = (struct gpio_reg){0};
				memset(bp.sma, 0, sizeof(bp.sma));
				for (int i = 0; i < 4; i++, n /= 3) {
					state[i] = n % 3; /* disabled, input, output */
					u32 *in = i < 2 ? &m1.gpio1 : &m2.gpio1;
					u32 *out = i < 2 ? &m2.gpio2 : &m1.gpio2;
					*in |= (state[i] == 1 ? SMA_ENABLE | 1 : 0) << ((i & 1) * 16);
					*out |= (state[i] == 2 ? SMA_ENABLE | 1 : 0) << ((i & 1) * 16);
				}
				struct gpio_reg before1 = m1, before2 = m2;
				writes = 0;
				ptp_ocp_sma_fb_init(&bp);
				assert(!writes && !memcmp(&m1, &before1, sizeof(m1)) && !memcmp(&m2, &before2, sizeof(m2)));
				for (int i = 0; i < 4; i++) {
					assert(bp.sma[i].disabled == (state[i] == 0));
					assert(bp.sma[i].mode == (state[i] == 2 ? SMA_MODE_OUT : SMA_MODE_IN));
					if (only_init)
						continue;
					u64 value;
					assert(!ptp_ocp_dpll_frequency_get(NULL, &bp.sma[i], NULL, &bp, &value, NULL));
					assert(value == (state[i] ? 1 : 0));
					if (!state[i]) {
						assert(!netlink_set(&bp, i, 1));
						assert(!bp.sma[i].disabled);
					}
				}
			}
		}
		/* Legacy fixed directions have no enable bit; zero remains 10 MHz. */
		memset(bp.sma, 0, sizeof(bp.sma));
		m1 = (struct gpio_reg){0}; m2 = (struct gpio_reg){.gpio2 = UINT32_MAX};
		op.tbl[0] = ptp_ocp_sma_in;
		ptp_ocp_sma_fb_init(&bp);
		assert(bp.sma[0].fixed_dir && !bp.sma[0].disabled);
		if (!only_init)
			check_frequency(&bp, 10000000);
		printf("PASS: 243 FB/ADVA/X1 rebind states, all four connectors, zero writes, legacy fixed directions; DPLL checks %s\n", only_init ? "not used" : "passed");
	} else {
		assert(!"unknown review test");
	}
}

int main(int argc, char **argv)
{
	if (argc == 2) { review_cases(argv[1]); return 0; }
	struct gpio_reg map1 = {0}, map2 = {0};
	struct ptp_ocp bp = {.sma_map1 = &map1, .sma_map2 = &map2};
	struct ocp_sma_op op = {.tbl = {ptp_ocp_sma_in, ptp_ocp_sma_out},
		.get = ptp_ocp_sma_fb_get, .set_inputs = ptp_ocp_sma_fb_set_inputs,
		.set_output = ptp_ocp_sma_fb_set_output};
	const struct ocp_selector *tables[] = {ptp_ocp_sma_in, ptp_ocp_sma_out,
		ptp_ocp_art_sma_in, ptp_ocp_art_sma_out};
	bp.sma_op = &op;

	/* The setter must use values, not array positions, for every table. */
	op.set_inputs = op.set_output = capture_set;
	for (unsigned t = 0; t < ARRAY_SIZE(tables); t++) {
		bp.sma[0].mode = t & 1;
		op.tbl[t & 1] = tables[t];
		for (unsigned j = 0; tables[t][j].name; j++) {
			u64 hz = tables[t][j].frequency;
			unsigned first = 0;
			while (tables[t][first].frequency != hz)
				first++;
			assert(!ptp_ocp_dpll_frequency_set(NULL, &bp.sma[0], NULL, &bp, hz, NULL));
			assert((last_value & SMA_SELECT_MASK) == (tables[t][first].value & SMA_SELECT_MASK));
		}
	}
	puts("PASS: DPLL writes hardware values for FB and ART input/output tables");
	op.tbl[0] = ptp_ocp_sma_in; op.tbl[1] = ptp_ocp_sma_out;
	op.set_inputs = ptp_ocp_sma_fb_set_inputs; op.set_output = ptp_ocp_sma_fb_set_output;
	bp.sma[0].mode = SMA_MODE_IN;
	map1.gpio1 = SMA_ENABLE | 0x10;
	check_frequency(&bp, 10000);
	assert(!ptp_ocp_sma_store_val(&bp, SMA_DISABLE, SMA_MODE_IN, 1));
	assert(bp.sma[0].disabled);
	check_frequency(&bp, 0);
	/* DPLL's get/compare/set must not skip this request. */
	u64 old;
	assert(!ptp_ocp_dpll_frequency_get(NULL, &bp.sma[0], NULL, &bp, &old, NULL));
	assert(old != 10000000);
	assert(!ptp_ocp_dpll_frequency_set(NULL, &bp.sma[0], NULL, &bp, 10000000, NULL));
	assert(!bp.sma[0].disabled && (map1.gpio1 & SMA_ENABLE));
	check_frequency(&bp, 10000000);
	bp.sma[0].mode = SMA_MODE_OUT;
	assert(!ptp_ocp_dpll_frequency_set(NULL, &bp.sma[0], NULL, &bp, 77500, NULL));
	check_frequency(&bp, 77500);
	assert((map2.gpio2 & SMA_SELECT_MASK) == 0x20);
	puts("PASS: enabled readback, disabled 0 Hz, 10 MHz re-enable, DCF77 77500 Hz");
#ifdef HAVE_WIWI_INIT
	op.tbl[1] = ptp_ocp_wiwi_sma_out;
	bp.wiwi = true;
	/* All direction combinations, invalid outputs, and neighboring fields. */
	for (unsigned dirs = 0; dirs < 16; dirs++) {
		for (int bad = 0; bad < 4; bad++) {
			memset(bp.sma, 0, sizeof(bp.sma));
			map1 = (struct gpio_reg){0}; map2 = (struct gpio_reg){0};
			for (int i = 0; i < 4; i++) {
				bool out = dirs & BIT(i);
				u32 *inreg = i < 2 ? &map1.gpio1 : &map2.gpio1;
				u32 *outreg = i < 2 ? &map2.gpio2 : &map1.gpio2;
				unsigned shift = (i & 1) * 16;
				*inreg |= (0x2U | (out ? 0 : SMA_ENABLE)) << shift;
				*outreg |= ((i == bad ? 8U : 0x20U) | (out ? SMA_ENABLE : 0)) << shift;
			}
			struct gpio_reg before1 = map1, before2 = map2;
			writes = 0;
			ptp_ocp_sma_wiwi_init(&bp);
			assert(writes == !!(dirs & BIT(bad)));
			assert(map1.gpio1 == before1.gpio1 && map2.gpio1 == before2.gpio1);
			for (int i = 0; i < 4; i++) {
				u32 before = i < 2 ? before2.gpio2 : before1.gpio2;
				u32 after = i < 2 ? map2.gpio2 : map1.gpio2;
				unsigned shift = (i & 1) * 16;
				u32 expected = ((dirs & BIT(i)) && i == bad) ?
					(SMA_ENABLE | (i & 1)) : ((before >> shift) & 0xffff);
				assert(((after >> shift) & 0xffff) == expected);
				assert(bp.sma[i].mode == ((dirs & BIT(i)) ? SMA_MODE_OUT : SMA_MODE_IN));
			}
		}
	}
	puts("PASS: 64 WiWi bind-time route cases preserve inputs, directions and adjacent output fields");
	/* Fixed-direction firmware has no usable map2 output register. */
	memset(bp.sma, 0, sizeof(bp.sma));
	map1 = (struct gpio_reg){.gpio1 = 0x00020001, .gpio2 = 0x00080008};
	map2 = (struct gpio_reg){.gpio1 = 0x00400004, .gpio2 = UINT32_MAX};
	writes = 0;
	ptp_ocp_sma_wiwi_init(&bp);
	assert(writes == 2 && map1.gpio2 == 0x00010000);
	assert(map1.gpio1 == 0x00020001 && map2.gpio1 == 0x00400004);
	assert(map2.gpio2 == UINT32_MAX);
	/* Without a mux all functions are fixed, so no normalization writes. */
	memset(bp.sma, 0, sizeof(bp.sma));
	bp.sma_map1 = NULL;
	writes = 0;
	ptp_ocp_sma_wiwi_init(&bp);
	assert(!writes);
	bp.sma_map1 = &map1;
	memset(bp.sma, 0, sizeof(bp.sma));
	/* Every supported output is retained byte-for-byte. */
	for (unsigned i = 0; ptp_ocp_wiwi_sma_out[i].name; i++) {
		u32 val = ptp_ocp_wiwi_sma_out[i].value | SMA_ENABLE;
		map1.gpio1 = 0;
		map1.gpio2 = val | (val << 16);
		map2.gpio2 = val | (val << 16);
		writes = 0;
		ptp_ocp_sma_wiwi_init(&bp);
		assert(!writes && map1.gpio2 == map2.gpio2);
	}
	puts("PASS: fixed direction, absent mux, and every valid WiWi output preserved");
	char buf[4096];
	bp.sma[0].mode = SMA_MODE_OUT;
	map2.gpio2 = SMA_ENABLE | 8;
	assert(ptp_ocp_sma_show(&bp, 1, buf, 0, 0) == -EIO);
	map2.gpio2 = SMA_ENABLE | 0x20;
	assert(ptp_ocp_sma_show(&bp, 1, buf, 0, 0) > 0);
	assert(!strcmp(buf, "OUT: DCF\n"));
	puts("PASS: unsupported WiWi output read returns EIO; valid read uses an existing ABI signal name");
#endif
}
