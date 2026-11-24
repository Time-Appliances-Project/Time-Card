// SPDX-License-Identifier: GPL-2.0-only
#include <assert.h>
#include <errno.h>
#include <stdbool.h>
#include <stdio.h>

#define SJA1105E_DEVICE_ID 0
#define SJA1105T_DEVICE_ID 1
#define BLK_IDX_AVB_PARAMS 0
#define PTP_STRICT_FLAGS 8
#define PTP_ENABLE_FEATURE 1
#define PTP_EXTTS_EDGES 6
enum ptp_pin_function { PTP_PF_NONE, PTP_PF_EXTTS, PTP_PF_PEROUT };
struct ptp_extts_request { unsigned int index, flags; };
struct sja1105_avb_params_entry { bool cas_master; };
struct sja1105_ptp_data { bool extts_enabled; int extts_timer; };
struct chip_info { unsigned int device_id; };
struct sja1105_private {
	struct { struct { void *entries; } tables[1]; } static_config;
	struct chip_info *info;
	struct sja1105_ptp_data ptp_data;
};
static unsigned int writes, armed, deleted;
static int write_error;
static int sja1105_dynamic_config_write(struct sja1105_private *p, int block,
				       int index, void *entry, bool keep)
{
	(void)p; (void)block; (void)index; (void)entry; (void)keep;
	writes++;
	return write_error;
}
static void sja1105_ptp_extts_setup_timer(struct sja1105_ptp_data *p)
{
	(void)p; armed++;
}
static void timer_delete_sync(int *timer) { (void)timer; deleted++; }
#include "runtime.inc"

int main(void)
{
	for (unsigned int kind = 0; kind < 7; kind++) {
		unsigned int chip = (kind + 2) % 7;
		for (unsigned int output = 0; output < 2; output++) {
			struct chip_info info = {chip};
			struct sja1105_avb_params_entry avb = {output};
			struct sja1105_private p = {.info = &info};
			struct ptp_extts_request req = {};
			p.static_config.tables[0].entries = &avb;
			p.ptp_data.extts_enabled = true;
			writes = armed = deleted = 0;
			assert(!sja1105_extts_enable(&p, &req, false));
			printf("chip=%u output=%u writes=%u after=%u\n", chip, output, writes, avb.cas_master);
			fflush(stdout);
			assert(avb.cas_master == output && !writes && !armed);
			assert(!p.ptp_data.extts_enabled && deleted == 1);
			assert(!sja1105_extts_enable(&p, &req, false));
			assert(!writes && deleted == 2);
			if (chip >= 2) {
				assert(!sja1105_extts_enable(&p, &req, true));
				assert(!avb.cas_master && p.ptp_data.extts_enabled && armed == 1);
				assert(writes == output);
			}
			req.index = 1;
			assert(sja1105_extts_enable(&p, &req, false) == -EOPNOTSUPP);
		}
	}
	struct chip_info info = {2};
	struct sja1105_avb_params_entry avb = {true};
	struct sja1105_private p = {.info = &info};
	struct ptp_extts_request req = {.flags = PTP_STRICT_FLAGS | PTP_ENABLE_FEATURE};
	p.static_config.tables[0].entries = &avb;
	armed = deleted = 0;
	assert(sja1105_extts_enable(&p, &req, true) == -EOPNOTSUPP);
	req.flags = 0;
	write_error = -EIO;
	assert(sja1105_extts_enable(&p, &req, true) == -EIO);
	assert(!p.ptp_data.extts_enabled && !armed);
	assert(!sja1105_extts_enable(&p, &req, false));
	assert(deleted == 1);
	puts("PASS: 14 chip/direction cases; repeated disable, enable, invalid request and SPI-error paths; no hardware");
	return 0;
}
