/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef ISPCS_PTM_POLICY_H
#define ISPCS_PTM_POLICY_H

#define GEN1_OFF 0x0021d87cU
#define GEN1_ON  0x0021d07cU
#define GEN1_REG 0x8e64
#define SNAPSHOT_BYTES 72

static inline int serial_ok(const char *p)
{
	unsigned int i = 0;
	if (!p)
		return 0;
	while (i < 15 && p[i]) {
		char c = p[i++];
		if (!(('0' <= c && c <= '9') || ('a' <= c && c <= 'f') ||
		      ('A' <= c && c <= 'F')))
			return 0;
	}
	return i == 8 || i == 14;
}

static inline int supported_profile(unsigned int version, unsigned int cfg,
				    unsigned int cls, unsigned int sub)
{
	return (version == 0x0581 && cfg == 2 && cls == 2 && sub == 13) ||
	       (version == 0x0500 && cfg == 1 && cls == 1 && sub == 3);
}

/* No other controllers, link speeds or register states permit a write. */
static inline int intel_gen1(unsigned int vendor, unsigned int device,
			     unsigned int rev, unsigned long long bar_bytes, int gen1)
{
	return gen1 && vendor == 0x8086 && device == 0x7f6e &&
	       rev == 0x10 && bar_bytes == 0x10000;
}

static inline int recognized_snapshot(const unsigned char *p)
{
	return p[0]=='U' && p[1]=='P' && p[2]=='T' && p[3]=='1' &&
	       p[4]==1 && p[5]==0 && p[6]==SNAPSHOT_BYTES && p[7]==0 &&
	       (p[8] & 3) == 3;
}

static inline int calibrated_snapshot(const unsigned char *p)
{
	return recognized_snapshot(p) && (p[8] & 31) == 31 &&
	       (p[16] || p[17] || p[18] || p[19]);
}
#endif
