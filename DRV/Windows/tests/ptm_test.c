/* SPDX-License-Identifier: BSD-3-Clause */
/* cc -std=c11 -Wall -Wextra -Werror ptm_test.c && ./a.out */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define TIMECARD_PTM_TEST 1
typedef uint32_t ULONG, *PULONG;
typedef uint64_t ULONGLONG;
typedef int NTSTATUS, BOOLEAN, WDFDEVICE;
typedef struct { int64_t QuadPart; } LARGE_INTEGER;
typedef struct {
    uint64_t CardNs, RootNs, RequestStart100ns, RequestEnd100ns;
    uint64_t T4Ns, MasterNs, RoundTripNs, ResponderNs;
} TIMECARD_PTM;
typedef struct {
    int BoardProfile, HardwareReady, RegisterLock;
    unsigned char *Bar0Base;
    unsigned Bar0Length;
} DEVICE_CONTEXT, *PDEVICE_CONTEXT;
typedef struct {
    void *Context;
    ULONG (*GetBusData)(void *, int, ULONG *, ULONG, ULONG);
    void (*InterfaceDereference)(void *);
} BUS_INTERFACE_STANDARD, *PINTERFACE;
enum { STATUS_SUCCESS, STATUS_NOT_SUPPORTED, STATUS_DEVICE_NOT_READY,
       STATUS_DATA_ERROR, STATUS_IO_TIMEOUT, STATUS_DEVICE_BUSY };
#define TIMECARD_BOARD_WIWI 2
#define TIMECARD_IS_ADVA(c) ((c)->BoardProfile == 5 || (c)->BoardProfile == 6)
#define PCI_WHICHSPACE_CONFIG 0
#define NT_SUCCESS(x) ((x) == 0)
#define KeStallExecutionProcessor(us) ((void)0)
#define KeQuerySystemTimePrecise(t) ((t)->QuadPart = 300)
#define WdfWaitLockAcquire(l,t) ((void)0)
#define WdfWaitLockRelease(l) ((void)0)
#define READ_REGISTER_ULONG(p) (*(p))
static ULONG config[1024], bar[65536], reads, triggers, delay, frozen;
static ULONG read_config(void *ctx, int type, ULONG *v, ULONG offset, ULONG size)
{
    (void)ctx; (void)type;
    assert(offset < sizeof(config) && size == 4);
    ++reads;
    *v = config[offset / 4];
    return 4;
}
static void release(void *ctx) { (void)ctx; }
static NTSTATUS query(int dev, PINTERFACE bus)
{
    (void)dev;
    *bus = (BUS_INTERFACE_STANDARD){NULL, read_config, release};
    return 0;
}
#define WdfFdoQueryForInterface(d,g,b,s,v,x) query(d,b)
static unsigned expected = 0x3000;
static void WRITE_REGISTER_ULONG(PULONG p, ULONG value)
{
    assert(p == bar + expected / 4);
    p[0] = value & 1;
    p[1] = 0;
    if (value != 3) return;
    ++triggers;
    if (frozen == 1) { p[1] = 2; return; }
    if (triggers == 1) return;
    p[1] = 1;
    p[4] = 1; p[5] = 4000;
    p[6] = delay;
    p[7] = 2; p[8] = frozen ? 1000 : triggers * 1000;
    p[9] = 2; p[10] = p[8] + 600;
}
#include "../ptm.c"
int main(void)
{
    DEVICE_CONTEXT ctx = {0, 1, 0, (unsigned char *)bar, sizeof(bar)};
    TIMECARD_PTM sample = {0};
#define READ() TimeCardGetPtm(0, &ctx, &sample)
    assert(READ() == STATUS_NOT_SUPPORTED && !reads);
    ctx.BoardProfile = 2;
    assert(READ() == STATUS_NOT_SUPPORTED);
    config[64] = 0x10000001;
    reads = 0;
    assert(READ() == STATUS_NOT_SUPPORTED && reads == 256);
    config[64] = 0x12000001;
    config[72] = 31; config[73] = 1;
    assert(READ() == STATUS_DEVICE_NOT_READY);
    config[74] = 1;
    ctx.Bar0Length = 0x3000;
    assert(READ() == STATUS_DEVICE_NOT_READY && !triggers);
    ctx.Bar0Length = sizeof(bar);
    frozen = 1;
    assert(READ() == STATUS_IO_TIMEOUT);
    frozen = 2; triggers = 0;
    assert(READ() == STATUS_DATA_ERROR);
    frozen = 0; triggers = 0; delay = 601;
    assert(READ() == STATUS_DATA_ERROR && !sample.CardNs);
    triggers = 0; delay = 200;
    assert(READ() == STATUS_SUCCESS && triggers == 3);
    assert(sample.RootNs == (1ULL << 32) + 3800 && sample.RoundTripNs == 600);
    expected = 0x30000;
    for (int board = 5; board <= 6; board++) {
        ctx.BoardProfile = board;
        ctx.Bar0Length = expected + 43;
        triggers = 0;
        assert(READ() == STATUS_DEVICE_NOT_READY && !triggers);
        ctx.Bar0Length++;
        assert(READ() == STATUS_SUCCESS && triggers == 3);
        assert(sample.RootNs == (1ULL << 32) + 3800);
    }
    ctx.BoardProfile = 2;
    expected = 0x3000;
    assert(sample.CardNs == (2ULL << 32) + 3000 && !bar[0x3000 / 4]);
    puts("PASS ADVA X1, X2 and WiWi PTM discovery, disabled path, bounds, timeout, stale exchange, delay and projection");
}
