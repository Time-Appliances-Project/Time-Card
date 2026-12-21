/* SPDX-License-Identifier: BSD-3-Clause */
/* WiWi Rev02 PCIe PTM requester. See ptp_ocp_syncdevicetime in DRV/Linux. */
#ifndef TIMECARD_PTM_TEST
#include "timecard.h"
#include <wdmguid.h>
#endif

/* The WiWi image tested in the lab did not deliver a validated exchange.
   Leave the requester dormant until that gateware is qualified. */
#if defined(TIMECARD_WIWI_PTM_QUALIFICATION) || defined(TIMECARD_PTM_TEST)
#define WIWI_PTM_BASE 0x3000u
#define PTM_VALID 1u
#define PTM_BUSY 2u
#define PTM_MAX_RTT_NS 100000u

static BOOLEAN
PtmConfigRead(BUS_INTERFACE_STANDARD *bus, ULONG offset, ULONG *value)
{
    return bus->GetBusData(bus->Context, PCI_WHICHSPACE_CONFIG, value,
                           offset, sizeof(*value)) == sizeof(*value) &&
           *value != 0xffffffffu;
}

/* Only the PCI bus driver may enable the upstream path. */
static NTSTATUS
PtmCheckPath(WDFDEVICE device)
{
    BUS_INTERFACE_STANDARD bus;
    ULONG offset = 0x100, header, caps, control, hops;
    NTSTATUS status = WdfFdoQueryForInterface(device, &GUID_BUS_INTERFACE_STANDARD,
        (PINTERFACE)&bus, sizeof(bus), 1, NULL);
    if (!NT_SUCCESS(status))
        return status;
    status = STATUS_NOT_SUPPORTED;
    for (hops = 0; hops < 256 && offset >= 0x100 &&
         offset <= 0xffc && !(offset & 3); ++hops) {
        if (!PtmConfigRead(&bus, offset, &header) || !header)
            break;
        if ((header & 0xffff) == 0x1f) {
            if (offset <= 0xff4 && PtmConfigRead(&bus, offset + 4, &caps) &&
                (caps & 1) && PtmConfigRead(&bus, offset + 8, &control))
                status = (control & 1) ? STATUS_SUCCESS : STATUS_DEVICE_NOT_READY;
            break;
        }
        offset = header >> 20;
    }
    bus.InterfaceDereference(bus.Context);
    return status;
}

static ULONGLONG
PtmReadTime(PULONG high)
{
    ULONG low = READ_REGISTER_ULONG(high + 1);
    return ((ULONGLONG)READ_REGISTER_ULONG(high) << 32) | low;
}

/* A first exchange after reset has no previous response. Like the Linux
   requester, wait for idle here, not for a valid master timestamp. */
static NTSTATUS
PtmPrime(PULONG csr)
{
    ULONG i, state;
    WRITE_REGISTER_ULONG(csr, 0);
    for (i = 0; i < 100; ++i) {
        if (!READ_REGISTER_ULONG(csr + 1))
            break;
        KeStallExecutionProcessor(1);
    }
    if (i == 100)
        return STATUS_DEVICE_BUSY;
    WRITE_REGISTER_ULONG(csr, 3u);
    for (i = 0; i < 100; ++i) {
        state = READ_REGISTER_ULONG(csr + 1);
        if (!(state & PTM_BUSY))
            return STATUS_SUCCESS;
        KeStallExecutionProcessor(1);
    }
    return STATUS_IO_TIMEOUT;
}

static NTSTATUS
PtmDialog(PULONG csr, TIMECARD_PTM *sample)
{
    ULONG i, state;
    LARGE_INTEGER now;
    KeQuerySystemTimePrecise(&now);
    sample->RequestStart100ns = now.QuadPart;
    WRITE_REGISTER_ULONG(csr, 3u); /* enable + trigger */
    for (i = 0; i < 100; ++i) {
        state = READ_REGISTER_ULONG(csr + 1);
        if (state == 0xffffffffu)
            return STATUS_DEVICE_NOT_READY;
        if ((state & (PTM_BUSY | PTM_VALID)) == PTM_VALID) {
            KeQuerySystemTimePrecise(&now);
            sample->RequestEnd100ns = now.QuadPart;
            sample->CardNs = PtmReadTime(csr + 7);
            sample->T4Ns = PtmReadTime(csr + 9);
            sample->MasterNs = PtmReadTime(csr + 4);
            sample->ResponderNs = READ_REGISTER_ULONG(csr + 6);
            if (READ_REGISTER_ULONG(csr + 1) != state ||
                !sample->CardNs || sample->T4Ns <= sample->CardNs ||
                sample->T4Ns - sample->CardNs > PTM_MAX_RTT_NS ||
                sample->RequestEnd100ns < sample->RequestStart100ns)
                return STATUS_DATA_ERROR;
            return STATUS_SUCCESS;
        }
        KeStallExecutionProcessor(1);
    }
    return STATUS_IO_TIMEOUT;
}

NTSTATUS
TimeCardGetPtm(WDFDEVICE device, PDEVICE_CONTEXT context, TIMECARD_PTM *output)
{
    TIMECARD_PTM first = {0}, second = {0};
    NTSTATUS status;
    PULONG csr;
    ULONG oldControl;
    ULONGLONG propagation;

    /* PrepareHardware also checks PCI revision, subsystem and BAR geometry. */
    if (context->BoardProfile != TIMECARD_BOARD_WIWI)
        return STATUS_NOT_SUPPORTED;
    status = PtmCheckPath(device);
    if (!NT_SUCCESS(status))
        return status;

    WdfWaitLockAcquire(context->RegisterLock, NULL);
    status = STATUS_DEVICE_NOT_READY;
    if (!context->HardwareReady || !context->Bar0Base ||
        context->Bar0Length < WIWI_PTM_BASE + 0x2cu)
        goto done;
    csr = (PULONG)(context->Bar0Base + WIWI_PTM_BASE);
    oldControl = READ_REGISTER_ULONG(csr);
    if ((oldControl & ~1u) || (READ_REGISTER_ULONG(csr + 1) & PTM_BUSY)) {
        status = STATUS_DEVICE_BUSY;
        goto done;
    }
    /* The responder delay refers to the previous exchange. Never share
       that state across readers, power transitions or failed requests. */
    status = PtmPrime(csr);
    if (NT_SUCCESS(status))
        status = PtmDialog(csr, &first);
    if (NT_SUCCESS(status))
        status = PtmDialog(csr, &second);
    WRITE_REGISTER_ULONG(csr, oldControl);
    if (!NT_SUCCESS(status))
        goto done;
    second.RoundTripNs = first.T4Ns - first.CardNs;
    status = STATUS_DATA_ERROR;
    if (second.CardNs <= first.T4Ns ||
        second.ResponderNs > second.RoundTripNs ||
        second.MasterNs == ~(ULONGLONG)0)
        goto done;
    propagation = (second.RoundTripNs - second.ResponderNs) >> 1;
    if (second.MasterNs <= propagation)
        goto done;
    second.RootNs = second.MasterNs - propagation;
    *output = second;
    status = STATUS_SUCCESS;
done:
    WdfWaitLockRelease(context->RegisterLock);
    return status;
}
#else
NTSTATUS
TimeCardGetPtm(WDFDEVICE device, PDEVICE_CONTEXT context, TIMECARD_PTM *output)
{
    UNREFERENCED_PARAMETER(device);
    UNREFERENCED_PARAMETER(context);
    UNREFERENCED_PARAMETER(output);
    return STATUS_NOT_SUPPORTED;
}
#endif
