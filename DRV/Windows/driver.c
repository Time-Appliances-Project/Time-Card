/* SPDX-License-Identifier: BSD-3-Clause */
/* Time Card Windows KMDF driver: entry, PnP, and BAR discovery. */

#include "timecard.h"
#include <wdmguid.h>

static int
TimeCardHexDigit(WCHAR value)
{
    if (value >= L'0' && value <= L'9')
        return value - L'0';
    if (value >= L'A' && value <= L'F')
        return value - L'A' + 10;
    if (value >= L'a' && value <= L'f')
        return value - L'a' + 10;
    return -1;
}

static BOOLEAN
TimeCardFindPciField(const WCHAR *hardwareIds, ULONG characters,
                     const WCHAR *field, ULONG digits, PULONG value)
{
    ULONG i;

    for (i = 0; i + 4u + digits <= characters; ++i) {
        ULONG parsed = 0;
        ULONG j;

        /*
         * A PCI hardware ID begins with "PCI\VEN_"; subsequent fields begin
         * after '&'.  Requiring '&' for every field silently discarded the
         * vendor ID and made all non-Facebook cards fall back to that board
         * profile even when their INF match was exact.
         */
        if (i == 0 ||
            (hardwareIds[i - 1u] != L'\\' &&
             hardwareIds[i - 1u] != L'&')) {
            continue;
        }
        for (j = 0; j < 4u; ++j) {
            WCHAR actual = hardwareIds[i + j];
            WCHAR expected = field[j];

            if (actual >= L'a' && actual <= L'z')
                actual -= L'a' - L'A';
            if (actual != expected)
                break;
        }
        if (j != 4u)
            continue;
        for (j = 0; j < digits; ++j) {
            int digit = TimeCardHexDigit(hardwareIds[i + 4u + j]);

            if (digit < 0)
                break;
            parsed = (parsed << 4) | (ULONG)digit;
        }
        if (j == digits) {
            *value = parsed;
            return TRUE;
        }
    }
    return FALSE;
}

static VOID
TimeCardGetPciIdentity(WDFDEVICE device, PUSHORT vendorId,
                       PUSHORT deviceId, PUCHAR revision)
{
    WCHAR hardwareIds[512];
    ULONG bytes = 0;
    ULONG characters;
    ULONG value;
    NTSTATUS status;

    *vendorId = MAXUSHORT;
    *deviceId = MAXUSHORT;
    *revision = TIMECARD_PCI_REVISION_UNKNOWN;
    RtlZeroMemory(hardwareIds, sizeof(hardwareIds));
    status = WdfDeviceQueryProperty(
        device, DevicePropertyHardwareID, sizeof(hardwareIds),
        hardwareIds, &bytes);
    if (!NT_SUCCESS(status))
        return;

    characters = bytes / sizeof(hardwareIds[0]);
    if (characters > RTL_NUMBER_OF(hardwareIds))
        characters = RTL_NUMBER_OF(hardwareIds);
    if (TimeCardFindPciField(hardwareIds, characters, L"VEN_", 4u, &value))
        *vendorId = (USHORT)value;
    if (TimeCardFindPciField(hardwareIds, characters, L"DEV_", 4u, &value))
        *deviceId = (USHORT)value;
    if (TimeCardFindPciField(hardwareIds, characters, L"REV_", 2u, &value))
        *revision = (UCHAR)value;
}

static VOID
TimeCardConfigureBoardProfile(PDEVICE_CONTEXT context)
{
    if (context->PciVendorId == 0xad5au &&
        (context->PciDeviceId == 0x0410u || context->PciDeviceId == 0x0420u)) {
        context->BoardProfile = context->PciDeviceId == 0x0410u ?
            TIMECARD_BOARD_PROFILE_ADVA_X1 : TIMECARD_BOARD_PROFILE_ADVA_X2;
        context->SubsystemMask = 0;
    } else if (context->PciVendorId == 0x1ad7u &&
        context->PciDeviceId == 0xa000u) {
        context->BoardProfile = TIMECARD_BOARD_ART;
        context->SubsystemMask = TIMECARD_SUBSYSTEM_MASK_ART;
    } else if (context->PciVendorId == 0x2163u &&
               context->PciDeviceId == 0x1008u) {
        context->BoardProfile = TIMECARD_BOARD_WIWI;
        context->SubsystemMask = TIMECARD_SUBSYSTEM_MASK_ALL &
            ~(TIMECARD_SUBSYSTEM_BIT(TimeCardSubsystemGnss2) |
              TIMECARD_SUBSYSTEM_BIT(TimeCardSubsystemFlash));
    } else if (context->PciVendorId == 0x18d4u &&
               context->PciDeviceId == 0x1008u) {
        context->BoardProfile = TIMECARD_BOARD_CELESTICA;
        context->SubsystemMask = TIMECARD_SUBSYSTEM_MASK_ALL &
            ~TIMECARD_SUBSYSTEM_BIT(TimeCardSubsystemGnss2);
    } else {
        /*
         * Meta/Facebook uses the two fb resource maps from Linux. Keep that
         * profile as the conservative fallback if Windows omits a useful
         * hardware ID. Celestica shares those MMIO maps but has a different
         * PCA9546A sensor population and therefore has its own sensor profile.
         */
        context->BoardProfile = TIMECARD_BOARD_FB;
        context->SubsystemMask = TIMECARD_SUBSYSTEM_MASK_ALL;
    }
}

static BOOLEAN
TimeCardRangeFits(ULONG barLength, ULONG offset, ULONG length)
{
    return offset <= barLength && length <= barLength - offset;
}

static ULONG
TimeCardCountInterruptMessages(WDFCMRESLIST resourcesRaw,
                               WDFCMRESLIST resourcesTranslated)
{
    ULONG i;
    ULONG messages = 0;
    ULONG count = WdfCmResourceListGetCount(resourcesTranslated);

    for (i = 0; i < count; ++i) {
        PCM_PARTIAL_RESOURCE_DESCRIPTOR translated;
        PCM_PARTIAL_RESOURCE_DESCRIPTOR raw;

        translated = WdfCmResourceListGetDescriptor(resourcesTranslated, i);
        raw = WdfCmResourceListGetDescriptor(resourcesRaw, i);
        if (translated == NULL || translated->Type != CmResourceTypeInterrupt)
            continue;

        if ((translated->Flags & CM_RESOURCE_INTERRUPT_MESSAGE) != 0 &&
            raw != NULL && raw->Type == CmResourceTypeInterrupt &&
            raw->u.MessageInterrupt.Raw.MessageCount != 0) {
            messages += raw->u.MessageInterrupt.Raw.MessageCount;
        } else {
            ++messages;
        }
    }
    return messages;
}

static BOOLEAN
TimeCardUartMessageRangeRelevant(PDEVICE_CONTEXT context, ULONG first,
                                 ULONG count)
{
    static const ULONG msiMessages[TIMECARD_UART_COUNT] = {
        3u, 4u, 5u, 10u
    };
    static const ULONG msixMessages[TIMECARD_UART_COUNT] = {
        35u, 36u, 37u, 42u
    };
    static const ULONG artMessages[TIMECARD_UART_COUNT] = {
        3u, MAXULONG, 7u, MAXULONG
    };
    const ULONG *messages = context->Layout == TIMECARD_LAYOUT_MSIX ?
        msixMessages : context->Layout == TIMECARD_LAYOUT_ART ?
        artMessages : msiMessages;
    ULONG port;

    for (port = 0; port < TIMECARD_UART_COUNT; ++port) {
        if (context->Uart[port] != NULL &&
            messages[port] != MAXULONG && messages[port] >= first &&
            messages[port] - first < count) {
            return TRUE;
        }
    }
    return TimeCardTimestampMessageRangeRelevant(context, first, count) ||
           TimeCardSignalMessageRangeRelevant(context, first, count);
}

static VOID
TimeCardResetInterruptState(PDEVICE_CONTEXT context)
{
    /* KMDF deletes interrupts created in PrepareHardware after ReleaseHardware. */
    context->UartInterruptCount = 0;
    context->InterruptsConnected = FALSE;
    RtlZeroMemory(context->UartInterrupt, sizeof(context->UartInterrupt));
    context->WiwiIrqMask = 0;
    context->TimestampInterruptMask = 0u;
    context->SignalInterruptMask = 0u;
}

static NTSTATUS
TimeCardCreateUartInterrupts(PDEVICE_CONTEXT context,
                             WDFCMRESLIST resourcesRaw,
                             WDFCMRESLIST resourcesTranslated)
{
    WDF_INTERRUPT_CONFIG config;
    WDF_OBJECT_ATTRIBUTES attributes;
    ULONG messageBase = 0;
    ULONG i;

    TimeCardResetInterruptState(context);
    for (i = 0; i < WdfCmResourceListGetCount(resourcesTranslated); ++i) {
        PCM_PARTIAL_RESOURCE_DESCRIPTOR translated =
            WdfCmResourceListGetDescriptor(resourcesTranslated, i);
        PCM_PARTIAL_RESOURCE_DESCRIPTOR raw =
            WdfCmResourceListGetDescriptor(resourcesRaw, i);
        ULONG messageCount;
        ULONG offset;
        NTSTATUS status;
        WDFINTERRUPT interrupt;
        PTIMECARD_UART_INTERRUPT_CONTEXT interruptContext;

        if (translated == NULL || raw == NULL ||
            translated->Type != CmResourceTypeInterrupt ||
            raw->Type != CmResourceTypeInterrupt) {
            continue;
        }

        messageCount = 1;
        if ((translated->Flags & CM_RESOURCE_INTERRUPT_MESSAGE) != 0 &&
            raw->u.MessageInterrupt.Raw.MessageCount != 0) {
            messageCount = raw->u.MessageInterrupt.Raw.MessageCount;
        }
        /* KMDF assigns one object per message. A multi-message MSI resource
         * describes all of its messages in one descriptor. Claim them in
         * order, including unused entries, so the object and FPGA indices
         * still agree when PnP changes the allocation on restart. */
        if (messageCount > 64u - messageBase)
            return STATUS_DEVICE_CONFIGURATION_ERROR;
        WDF_INTERRUPT_CONFIG_INIT(&config, TimeCardEvtUartInterruptIsr, NULL);
        config.InterruptRaw = raw;
        config.InterruptTranslated = translated;
        config.AutomaticSerialization = FALSE;
        WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(
            &attributes, TIMECARD_UART_INTERRUPT_CONTEXT);
        for (offset = 0; offset < messageCount; ++offset) {
            status = WdfInterruptCreate(context->Device, &config, &attributes,
                                        &interrupt);
            if (!NT_SUCCESS(status))
                return status;
            interruptContext = UartInterruptGetContext(interrupt);
            interruptContext->DeviceContext = context;
            interruptContext->MessageIndex = messageBase + offset;
            context->UartInterrupt[messageBase + offset] = interrupt;
            ++context->UartInterruptCount;
        }
        if (context->BoardProfile == TIMECARD_BOARD_WIWI && messageBase >= 32u &&
            TimeCardUartMessageRangeRelevant(context, messageBase, messageCount))
            context->WiwiIrqMask |= 1u << (messageBase - 32u);
        TimeCardTimestampMarkInterruptRange(context, messageBase, messageCount);
        TimeCardSignalMarkInterruptRange(context, messageBase, messageCount);
        messageBase += messageCount;
    }
    return context->UartInterruptCount != 0 || context->BoardProfile == TIMECARD_BOARD_WIWI ?
        STATUS_SUCCESS : STATUS_NOT_FOUND;
}

static NTSTATUS
TimeCardSelectArtLayout(PDEVICE_CONTEXT context)
{
    static const ULONG timestampOffsets[TIMECARD_TIMESTAMP_COUNT] = {
        TIMECARD_TIMESTAMP0_OFFSET_ART,
        TIMECARD_TIMESTAMP1_OFFSET_ART,
        TIMECARD_TIMESTAMP2_OFFSET_ART,
        TIMECARD_TIMESTAMP3_OFFSET_ART,
        TIMECARD_TIMESTAMP4_OFFSET_ART,
        TIMECARD_TIMESTAMP5_OFFSET_ART
    };
    ULONG i;

    context->Layout = TIMECARD_LAYOUT_ART;
    context->ClockOffset = TIMECARD_CLOCK_OFFSET_ART;
    context->TodOffset = TIMECARD_OFFSET_NONE;
    context->NmeaOutOffset = TIMECARD_OFFSET_NONE;
    context->I2cOffset = TIMECARD_I2C_OFFSET_ART;
    context->FlashOffset = TIMECARD_FLASH_OFFSET_ART;
    context->FlashFirmwareOffset = TIMECARD_FLASH_FIRMWARE_OFFSET_ART;
    context->I2cController = TIMECARD_I2C_CONTROLLER_OCORES;
    context->FlashController = TIMECARD_FLASH_CONTROLLER_ALTERA;

    context->Regs = NULL;
    context->PpsMaster = NULL;
    context->PpsSlave = NULL;
    context->IrigMaster = NULL;
    context->IrigSlave = NULL;
    context->DcfMaster = NULL;
    context->DcfSlave = NULL;
    context->IrigMasterRouteManaged = FALSE;
    context->IrigSlaveRouteManaged = FALSE;
    context->DcfMasterRouteManaged = FALSE;
    context->DcfSlaveRouteManaged = FALSE;
    context->FpgaContractImageVersion = 0u;
    context->FpgaContractCapabilities = 0u;
    context->Tod = NULL;
    context->NmeaOut = NULL;
    context->SmaMap1 = NULL;
    context->SmaMap2 = NULL;
    context->ArtSma = NULL;
    context->ArtBoardConfig = NULL;
    context->Mro50 = NULL;
    context->PhaseReference = NULL;
    context->PhaseOscillator = NULL;
    for (i = 0; i < TIMECARD_TIMESTAMP_COUNT; ++i)
        context->Timestamp[i] = NULL;
    context->I2c = NULL;
    context->Flash = NULL;
    context->I2cKnownDeviceMask = 0;
    context->I2cLastStartTrace = 0;
    context->I2cLastStartEvents = 0;
    context->I2cLedAddress = 0;
    context->I2cEnvironmentAddress = 0;
    context->I2cImuAddress = 0;
    context->FlashJedecId = 0;
    context->FlashCapacity = 0;
    context->FlashFifoDepth = 0;
    for (i = 0; i < TIMECARD_UART_COUNT; ++i)
        context->Uart[i] = NULL;
    for (i = 0; i < TIMECARD_SIGNAL_COUNT; ++i) {
        context->Signal[i] = NULL;
        context->Frequency[i] = NULL;
    }

    if (!TimeCardRangeFits(context->Bar0Length, context->ClockOffset,
                           sizeof(OCP_REG))) {
        return STATUS_DEVICE_CONFIGURATION_ERROR;
    }
    context->Regs = (volatile OCP_REG *)(context->Bar0Base +
                                         context->ClockOffset);

    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_UART_GNSS_OFFSET_ART, 0x20u)) {
        context->Uart[TIMECARD_UART_GNSS] =
            context->Bar0Base + TIMECARD_UART_GNSS_OFFSET_ART;
    }
    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_UART_MAC_OFFSET_ART, 0x20u)) {
        context->Uart[TIMECARD_UART_MAC] =
            context->Bar0Base + TIMECARD_UART_MAC_OFFSET_ART;
    }
    if (TimeCardRangeFits(context->Bar0Length, TIMECARD_SMA_OFFSET_ART,
                          sizeof(TIMECARD_ART_SMA_REG))) {
        context->ArtSma = (volatile TIMECARD_ART_SMA_REG *)(
            context->Bar0Base + TIMECARD_SMA_OFFSET_ART);
    }
    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_BOARD_CONFIG_OFFSET_ART,
                          sizeof(ULONG))) {
        context->ArtBoardConfig = (volatile ULONG *)(
            context->Bar0Base + TIMECARD_BOARD_CONFIG_OFFSET_ART);
    }
    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_MRO50_OFFSET_ART,
                          sizeof(TIMECARD_MRO50_REG))) {
        context->Mro50 = (volatile TIMECARD_MRO50_REG *)(
            context->Bar0Base + TIMECARD_MRO50_OFFSET_ART);
    }
    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_PHASE_REFERENCE_OFFSET_ART,
                          sizeof(TIMECARD_TIMESTAMP_REG))) {
        context->PhaseReference = (volatile TIMECARD_TIMESTAMP_REG *)(
            context->Bar0Base + TIMECARD_PHASE_REFERENCE_OFFSET_ART);
    }
    if (TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_PHASE_OSCILLATOR_OFFSET_ART,
                          sizeof(TIMECARD_TIMESTAMP_REG))) {
        context->PhaseOscillator = (volatile TIMECARD_TIMESTAMP_REG *)(
            context->Bar0Base + TIMECARD_PHASE_OSCILLATOR_OFFSET_ART);
    }
    for (i = 0; i < TIMECARD_TIMESTAMP_COUNT; ++i) {
        if (TimeCardRangeFits(context->Bar0Length, timestampOffsets[i],
                              sizeof(TIMECARD_TIMESTAMP_REG))) {
            context->Timestamp[i] = (volatile TIMECARD_TIMESTAMP_REG *)(
                context->Bar0Base + timestampOffsets[i]);
        }
    }
    if (TimeCardRangeFits(context->Bar0Length, context->I2cOffset, 0x100u))
        context->I2c = context->Bar0Base + context->I2cOffset;
    if (TimeCardRangeFits(context->Bar0Length, context->FlashOffset,
                          TIMECARD_REGISTER_WINDOW_SIZE)) {
        context->Flash = context->Bar0Base + context->FlashOffset;
    }
    return STATUS_SUCCESS;
}

static NTSTATUS
TimeCardSelectLayout(PDEVICE_CONTEXT context)
{
    ULONG uartOffsets[TIMECARD_UART_COUNT];
    ULONG timestampOffsets[TIMECARD_TIMESTAMP_COUNT];
    ULONG smaMap1Offset;
    ULONG smaMap2Offset;
    ULONG signalBaseOffset;
    ULONG frequencyBaseOffset;
    ULONG ppsMasterOffset;
    ULONG ppsSlaveOffset;
    ULONG irigMasterOffset;
    ULONG irigSlaveOffset;
    ULONG dcfMasterOffset;
    ULONG dcfSlaveOffset;
    BOOLEAN useMsix;
    ULONG i;

    if (TIMECARD_IS_ADVA(context)) {
        BOOLEAN x1 = context->BoardProfile == TIMECARD_BOARD_PROFILE_ADVA_X1;
        // Fixed BAR0 map. X2 has neither the X1 output block nor its TOD core.
        if (!TimeCardRangeFits(context->Bar0Length, TIMECARD_CLOCK_OFFSET_MSI, sizeof(OCP_REG)) ||
            !TimeCardRangeFits(context->Bar0Length, TIMECARD_PPS_SLAVE_OFFSET_MSI, sizeof(TIMECARD_PPS_REG)))
            return STATUS_DEVICE_CONFIGURATION_ERROR;
        context->Layout = x1 ? TIMECARD_LAYOUT_ADVA_X1 : TIMECARD_LAYOUT_ADVA_X2;
        context->ClockOffset = TIMECARD_CLOCK_OFFSET_MSI;
        context->Regs = (volatile OCP_REG *)(context->Bar0Base + context->ClockOffset);
        context->PpsSlave = (volatile TIMECARD_PPS_REG *)(context->Bar0Base + TIMECARD_PPS_SLAVE_OFFSET_MSI);
        context->PpsMaster = x1 ? (volatile TIMECARD_PPS_REG *)(context->Bar0Base + TIMECARD_PPS_MASTER_OFFSET_MSI) : NULL;
        if (x1 && TimeCardRangeFits(context->Bar0Length, TIMECARD_TOD_OFFSET_MSI,
                                     sizeof(TIMECARD_TOD_SLAVE_REG))) {
            context->TodOffset = TIMECARD_TOD_OFFSET_MSI;
            context->Tod = (volatile TIMECARD_TOD_SLAVE_REG *)(context->Bar0Base + context->TodOffset);
        }
        return STATUS_SUCCESS;
    }
    if (context->BoardProfile == TIMECARD_BOARD_ART)
        return TimeCardSelectArtLayout(context);

    /*
     * The Linux ptp_ocp driver uses its rev1 register map for MSI gateware
     * and its rev2 map for MSI-X/LitePCIe gateware. PCI MSI can expose up to
     * 32 messages, while the current MSI-X image exposes 64. Older boards
     * commonly report PCI revision 00 and either 2 or 32 MSI messages.
     */
    if (context->BoardProfile == TIMECARD_BOARD_WIWI ||
        context->InterruptMessages > 32) {
        useMsix = TRUE;
    } else if (context->PciRevision != TIMECARD_PCI_REVISION_UNKNOWN) {
        useMsix = context->PciRevision >= 2;
    } else {
        useMsix = FALSE;
    }

    /*
     * Prefer the other known map when the selected core windows cannot fit
     * in the assigned BAR. This fails safely before any register access and
     * also covers firmware that does not publish a useful PCI revision.
     */
    if (useMsix &&
        (!TimeCardRangeFits(context->Bar0Length,
                            TIMECARD_CLOCK_OFFSET_MSIX, sizeof(OCP_REG)) ||
         !TimeCardRangeFits(context->Bar0Length,
                            TIMECARD_TOD_OFFSET_MSIX,
                            sizeof(TIMECARD_TOD_SLAVE_REG))) &&
        TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_CLOCK_OFFSET_MSI, sizeof(OCP_REG)) &&
        TimeCardRangeFits(context->Bar0Length,
                          TIMECARD_TOD_OFFSET_MSI,
                          sizeof(TIMECARD_TOD_SLAVE_REG))) {
        useMsix = FALSE;
    } else if (!useMsix &&
               (!TimeCardRangeFits(context->Bar0Length,
                                   TIMECARD_CLOCK_OFFSET_MSI,
                                   sizeof(OCP_REG)) ||
                !TimeCardRangeFits(context->Bar0Length,
                                   TIMECARD_TOD_OFFSET_MSI,
                                   sizeof(TIMECARD_TOD_SLAVE_REG))) &&
               TimeCardRangeFits(context->Bar0Length,
                                 TIMECARD_CLOCK_OFFSET_MSIX,
                                 sizeof(OCP_REG)) &&
               TimeCardRangeFits(context->Bar0Length,
                                 TIMECARD_TOD_OFFSET_MSIX,
                                 sizeof(TIMECARD_TOD_SLAVE_REG))) {
        useMsix = TRUE;
    }

    if (useMsix) {
        context->Layout = TIMECARD_LAYOUT_MSIX;
        context->ClockOffset = TIMECARD_CLOCK_OFFSET_MSIX;
        context->TodOffset = TIMECARD_TOD_OFFSET_MSIX;
        context->NmeaOutOffset = TIMECARD_NMEA_OUT_OFFSET_MSIX;
        timestampOffsets[0] = TIMECARD_TIMESTAMP0_OFFSET_MSIX;
        timestampOffsets[1] = TIMECARD_TIMESTAMP1_OFFSET_MSIX;
        timestampOffsets[2] = TIMECARD_TIMESTAMP2_OFFSET_MSIX;
        timestampOffsets[3] = TIMECARD_TIMESTAMP3_OFFSET_MSIX;
        timestampOffsets[4] = TIMECARD_TIMESTAMP4_OFFSET_MSIX;
        timestampOffsets[5] = TIMECARD_TIMESTAMP5_OFFSET_MSIX;
        ppsMasterOffset = TIMECARD_PPS_MASTER_OFFSET_MSIX;
        ppsSlaveOffset = TIMECARD_PPS_SLAVE_OFFSET_MSIX;
        irigMasterOffset = TIMECARD_IRIG_MASTER_OFFSET_MSIX;
        irigSlaveOffset = TIMECARD_IRIG_SLAVE_OFFSET_MSIX;
        dcfMasterOffset = TIMECARD_DCF_MASTER_OFFSET_MSIX;
        dcfSlaveOffset = TIMECARD_DCF_SLAVE_OFFSET_MSIX;
        uartOffsets[TIMECARD_UART_GNSS] = TIMECARD_UART_GNSS_OFFSET_MSIX;
        uartOffsets[TIMECARD_UART_GNSS2] = TIMECARD_UART_GNSS2_OFFSET_MSIX;
        uartOffsets[TIMECARD_UART_MAC] = TIMECARD_UART_MAC_OFFSET_MSIX;
        uartOffsets[TIMECARD_UART_NMEA] = TIMECARD_UART_NMEA_OFFSET_MSIX;
        smaMap1Offset = TIMECARD_SMA_MAP1_OFFSET_MSIX;
        smaMap2Offset = TIMECARD_SMA_MAP2_OFFSET_MSIX;
        signalBaseOffset = TIMECARD_SIGNAL_BASE_MSIX;
        frequencyBaseOffset = TIMECARD_FREQUENCY_BASE_MSIX;
        context->I2cOffset = TIMECARD_I2C_OFFSET_MSIX;
        context->FlashOffset = TIMECARD_FLASH_OFFSET_MSIX;
    } else {
        context->Layout = TIMECARD_LAYOUT_MSI;
        context->ClockOffset = TIMECARD_CLOCK_OFFSET_MSI;
        context->TodOffset = TIMECARD_TOD_OFFSET_MSI;
        context->NmeaOutOffset = TIMECARD_NMEA_OUT_OFFSET_MSI;
        timestampOffsets[0] = TIMECARD_TIMESTAMP0_OFFSET_MSI;
        timestampOffsets[1] = TIMECARD_TIMESTAMP1_OFFSET_MSI;
        timestampOffsets[2] = TIMECARD_TIMESTAMP2_OFFSET_MSI;
        timestampOffsets[3] = TIMECARD_TIMESTAMP3_OFFSET_MSI;
        timestampOffsets[4] = TIMECARD_TIMESTAMP4_OFFSET_MSI;
        timestampOffsets[5] = TIMECARD_TIMESTAMP5_OFFSET_MSI;
        ppsMasterOffset = TIMECARD_PPS_MASTER_OFFSET_MSI;
        ppsSlaveOffset = TIMECARD_PPS_SLAVE_OFFSET_MSI;
        irigMasterOffset = TIMECARD_IRIG_MASTER_OFFSET_MSI;
        irigSlaveOffset = TIMECARD_IRIG_SLAVE_OFFSET_MSI;
        dcfMasterOffset = TIMECARD_DCF_MASTER_OFFSET_MSI;
        dcfSlaveOffset = TIMECARD_DCF_SLAVE_OFFSET_MSI;
        uartOffsets[TIMECARD_UART_GNSS] = TIMECARD_UART_GNSS_OFFSET_MSI;
        uartOffsets[TIMECARD_UART_GNSS2] = TIMECARD_UART_GNSS2_OFFSET_MSI;
        uartOffsets[TIMECARD_UART_MAC] = TIMECARD_UART_MAC_OFFSET_MSI;
        uartOffsets[TIMECARD_UART_NMEA] = TIMECARD_UART_NMEA_OFFSET_MSI;
        smaMap1Offset = TIMECARD_SMA_MAP1_OFFSET_MSI;
        smaMap2Offset = TIMECARD_SMA_MAP2_OFFSET_MSI;
        signalBaseOffset = TIMECARD_SIGNAL_BASE_MSI;
        frequencyBaseOffset = TIMECARD_FREQUENCY_BASE_MSI;
        context->I2cOffset = TIMECARD_I2C_OFFSET_MSI;
        context->FlashOffset = TIMECARD_FLASH_OFFSET_MSI;
    }
    context->FlashFirmwareOffset = TIMECARD_FLASH_FIRMWARE_OFFSET_FB;
    context->I2cController = TIMECARD_I2C_CONTROLLER_XIIC;
    context->FlashController = TIMECARD_FLASH_CONTROLLER_XILINX;

    if (!TimeCardRangeFits(context->Bar0Length, context->ClockOffset,
                           sizeof(OCP_REG)) ||
        !TimeCardRangeFits(context->Bar0Length, context->TodOffset,
                           sizeof(TIMECARD_TOD_SLAVE_REG))) {
        return STATUS_DEVICE_CONFIGURATION_ERROR;
    }

    context->Regs = (volatile OCP_REG *)(context->Bar0Base +
                                         context->ClockOffset);
    context->Tod = (volatile TIMECARD_TOD_SLAVE_REG *)(
        context->Bar0Base + context->TodOffset);
    context->PpsMaster = TimeCardRangeFits(
        context->Bar0Length, ppsMasterOffset,
        sizeof(TIMECARD_PPS_REG)) ?
        (volatile TIMECARD_PPS_REG *)(context->Bar0Base +
                                       ppsMasterOffset) : NULL;
    context->PpsSlave = TimeCardRangeFits(
        context->Bar0Length, ppsSlaveOffset,
        sizeof(TIMECARD_PPS_REG)) ?
        (volatile TIMECARD_PPS_REG *)(context->Bar0Base +
                                       ppsSlaveOffset) : NULL;
    context->IrigMaster = TimeCardRangeFits(
        context->Bar0Length, irigMasterOffset,
        sizeof(TIMECARD_IRIG_MASTER_REG)) ?
        (volatile TIMECARD_IRIG_MASTER_REG *)(context->Bar0Base +
                                               irigMasterOffset) : NULL;
    context->IrigSlave = TimeCardRangeFits(
        context->Bar0Length, irigSlaveOffset,
        sizeof(TIMECARD_IRIG_SLAVE_REG)) ?
        (volatile TIMECARD_IRIG_SLAVE_REG *)(context->Bar0Base +
                                              irigSlaveOffset) : NULL;
    context->DcfMaster = TimeCardRangeFits(
        context->Bar0Length, dcfMasterOffset,
        sizeof(TIMECARD_DCF_MASTER_REG)) ?
        (volatile TIMECARD_DCF_MASTER_REG *)(context->Bar0Base +
                                              dcfMasterOffset) : NULL;
    context->DcfSlave = TimeCardRangeFits(
        context->Bar0Length, dcfSlaveOffset,
        sizeof(TIMECARD_DCF_SLAVE_REG)) ?
        (volatile TIMECARD_DCF_SLAVE_REG *)(context->Bar0Base +
                                             dcfSlaveOffset) : NULL;

    for (i = 0; i < TIMECARD_UART_COUNT; ++i) {
        if (i == TIMECARD_UART_GNSS2 &&
            (context->SubsystemMask &
             TIMECARD_SUBSYSTEM_BIT(TimeCardSubsystemGnss2)) == 0u) {
            context->Uart[i] = NULL;
            continue;
        }
        if (!TimeCardRangeFits(context->Bar0Length, uartOffsets[i], 0x20u))
            return STATUS_DEVICE_CONFIGURATION_ERROR;
        context->Uart[i] = context->Bar0Base + uartOffsets[i];
    }

    /* SMA routing is optional and must never prevent the controller booting. */
    context->SmaMap1 = NULL;
    context->SmaMap2 = NULL;
    context->ArtSma = NULL;
    context->ArtBoardConfig = NULL;
    context->Mro50 = NULL;
    context->NmeaOut = NULL;
    context->I2c = NULL;
    context->I2cKnownDeviceMask = 0;
    context->I2cLastStartTrace = 0;
    context->I2cLastStartEvents = 0;
    context->I2cLedAddress = 0;
    context->I2cEnvironmentAddress = 0;
    context->I2cImuAddress = 0;
    context->Flash = NULL;
    context->FlashJedecId = 0;
    context->FlashCapacity = 0;
    context->FlashFifoDepth = 0;
    for (i = 0; i < TIMECARD_SIGNAL_COUNT; ++i) {
        ULONG signalOffset = signalBaseOffset +
                             i * TIMECARD_REGISTER_WINDOW_SIZE;
        ULONG frequencyOffset = frequencyBaseOffset +
                                i * TIMECARD_REGISTER_WINDOW_SIZE;

        context->Signal[i] = TimeCardRangeFits(
            context->Bar0Length, signalOffset,
            sizeof(TIMECARD_SIGNAL_REG)) ?
            (volatile TIMECARD_SIGNAL_REG *)(context->Bar0Base +
                                              signalOffset) : NULL;
        context->Frequency[i] = TimeCardRangeFits(
            context->Bar0Length, frequencyOffset,
            sizeof(TIMECARD_FREQUENCY_REG)) ?
            (volatile TIMECARD_FREQUENCY_REG *)(context->Bar0Base +
                                                 frequencyOffset) : NULL;
    }
    for (i = 0; i < TIMECARD_TIMESTAMP_COUNT; ++i) {
        context->Timestamp[i] = TimeCardRangeFits(
            context->Bar0Length, timestampOffsets[i],
            sizeof(TIMECARD_TIMESTAMP_REG)) ?
            (volatile TIMECARD_TIMESTAMP_REG *)(context->Bar0Base +
                                                 timestampOffsets[i]) : NULL;
    }
    if (TimeCardRangeFits(context->Bar0Length, smaMap1Offset,
                          sizeof(TIMECARD_GPIO_REG)) &&
        TimeCardRangeFits(context->Bar0Length, smaMap2Offset,
                          sizeof(TIMECARD_GPIO_REG))) {
        context->SmaMap1 = (volatile TIMECARD_GPIO_REG *)(
            context->Bar0Base + smaMap1Offset);
        context->SmaMap2 = (volatile TIMECARD_GPIO_REG *)(
            context->Bar0Base + smaMap2Offset);
    }

    /*
     * The FPGA ToD Master/NMEA generator is optional on older images. Keep
     * its trusted static address for explicit NMEA IOCTLs, but do not read it
     * while selecting the layout: BAR coverage does not prove that an AXI
     * slave is decoded at this address.
     */
    if (TimeCardRangeFits(context->Bar0Length, context->NmeaOutOffset,
                          sizeof(TIMECARD_TOD_MASTER_REG))) {
        context->NmeaOut = (volatile TIMECARD_TOD_MASTER_REG *)(
            context->Bar0Base + context->NmeaOutOffset);
    }

    /* I2C is optional and is only initialized when an I2C IOCTL is used. */
    if (TimeCardRangeFits(context->Bar0Length, context->I2cOffset,
                          TIMECARD_REGISTER_WINDOW_SIZE)) {
        context->I2c = context->Bar0Base + context->I2cOffset;
    }

    /* WiWi uses a different flash image header and programming protocol. */
    if (context->BoardProfile == TIMECARD_BOARD_WIWI) {
        context->FlashOffset = TIMECARD_OFFSET_NONE;
        context->FlashFirmwareOffset = 0;
        context->FlashController = 0;
        return STATUS_SUCCESS;
    }
    /* The Xilinx SPI controller owns the FPGA firmware region of SPI-NOR. */
    if (TimeCardRangeFits(context->Bar0Length, context->FlashOffset,
                          TIMECARD_REGISTER_WINDOW_SIZE)) {
        context->Flash = context->Bar0Base + context->FlashOffset;
    }
    return STATUS_SUCCESS;
}

NTSTATUS
DriverEntry(PDRIVER_OBJECT driverObject, PUNICODE_STRING registryPath)
{
    WDF_DRIVER_CONFIG config;

    WDF_DRIVER_CONFIG_INIT(&config, TimeCardEvtDeviceAdd);
    return WdfDriverCreate(driverObject, registryPath,
                           WDF_NO_OBJECT_ATTRIBUTES, &config,
                           WDF_NO_HANDLE);
}

NTSTATUS
TimeCardEvtDeviceAdd(WDFDRIVER driver, PWDFDEVICE_INIT deviceInit)
{
    WDF_OBJECT_ATTRIBUTES attributes;
    WDF_PNPPOWER_EVENT_CALLBACKS powerCallbacks;
    WDF_IO_QUEUE_CONFIG queueConfig;
    WDF_FILEOBJECT_CONFIG fileConfig;
    DECLARE_CONST_UNICODE_STRING(symbolicLink, TIMECARD_DOS_DEVICE_NAME);
    PDEVICE_CONTEXT context;
    BOOLEAN enableHierarchy = FALSE;
    WDFDEVICE device;
    NTSTATUS status;

    UNREFERENCED_PARAMETER(driver);

    WdfDeviceInitSetDeviceType(deviceInit, FILE_DEVICE_UNKNOWN);
    WdfDeviceInitSetIoType(deviceInit, WdfDeviceIoBuffered);
    WdfDeviceInitSetCharacteristics(deviceInit, FILE_DEVICE_SECURE_OPEN,
                                    FALSE);
    WDF_FILEOBJECT_CONFIG_INIT(&fileConfig, WDF_NO_EVENT_CALLBACK,
                               WDF_NO_EVENT_CALLBACK,
                               TimeCardEvtFileCleanup);
    WdfDeviceInitSetFileObjectConfig(deviceInit, &fileConfig,
                                     WDF_NO_OBJECT_ATTRIBUTES);

    WDF_PNPPOWER_EVENT_CALLBACKS_INIT(&powerCallbacks);
    powerCallbacks.EvtDevicePrepareHardware = TimeCardEvtPrepareHardware;
    powerCallbacks.EvtDeviceReleaseHardware = TimeCardEvtReleaseHardware;
    powerCallbacks.EvtDeviceD0Entry = TimeCardEvtD0Entry;
    powerCallbacks.EvtDeviceD0Exit = TimeCardEvtD0Exit;
    powerCallbacks.EvtDeviceD0EntryPostInterruptsEnabled = TimeCardEvtInterruptsEnabled;
    powerCallbacks.EvtDeviceD0ExitPreInterruptsDisabled = TimeCardEvtInterruptsDisabling;
    WdfDeviceInitSetPnpPowerEventCallbacks(deviceInit, &powerCallbacks);

    WDF_OBJECT_ATTRIBUTES_INIT_CONTEXT_TYPE(&attributes, DEVICE_CONTEXT);
    attributes.ExecutionLevel = WdfExecutionLevelPassive;
    status = WdfDeviceCreate(&deviceInit, &attributes, &device);
    if (!NT_SUCCESS(status))
        return status;

    context = DeviceGetContext(device);
    RtlZeroMemory(context, sizeof(*context));
    context->Device = device;
    TimeCardGetPciIdentity(device, &context->PciVendorId,
                           &context->PciDeviceId,
                           &context->PciRevision);
    if (context->PciVendorId == MAXUSHORT || context->PciDeviceId == MAXUSHORT)
        return STATUS_DEVICE_CONFIGURATION_ERROR;
    TimeCardConfigureBoardProfile(context);

    WDF_OBJECT_ATTRIBUTES_INIT(&attributes);
    attributes.ParentObject = device;
    status = WdfWaitLockCreate(&attributes, &context->RegisterLock);
    if (!NT_SUCCESS(status))
        return status;

    WDF_IO_QUEUE_CONFIG_INIT_DEFAULT_QUEUE(&queueConfig,
                                            WdfIoQueueDispatchSequential);
    queueConfig.EvtIoDeviceControl = TimeCardEvtIoDeviceControl;
    status = WdfIoQueueCreate(device, &queueConfig,
                              WDF_NO_OBJECT_ATTRIBUTES, WDF_NO_HANDLE);
    if (!NT_SUCCESS(status))
        return status;

    status = WdfDeviceCreateDeviceInterface(
        device, &GUID_DEVINTERFACE_TIMECARD, NULL);
    if (!NT_SUCCESS(status))
        return status;

    /*
     * Preserve the original single-card path for existing tools.  A second
     * controller legitimately collides with that fixed name; it remains
     * reachable through its unique device-interface path and must not fail
     * AddDevice merely because the compatibility alias is already occupied.
     */
    status = WdfDeviceCreateSymbolicLink(device, &symbolicLink);
    if (!NT_SUCCESS(status) && status != STATUS_OBJECT_NAME_COLLISION &&
        status != STATUS_OBJECT_NAME_EXISTS)
        return status;

    if (TIMECARD_IS_ADVA(context))
        return STATUS_SUCCESS;
    status = TimeCardGetHierarchySetting(context, &enableHierarchy);
    if (!NT_SUCCESS(status)) {
        KdPrint(("timecard: hierarchy setting unavailable, status 0x%08lx; "
                 "starting controller only\n", status));
        return STATUS_SUCCESS;
    }
    if (!enableHierarchy)
        return STATUS_SUCCESS;

    status = TimeCardCreateSubsystemDevices(context);
    if (!NT_SUCCESS(status)) {
        /*
         * Subsystem nodes are descriptive children, not a prerequisite for
         * PHC/UART operation. Never fail the controller AddDevice path (and
         * therefore boot) merely because optional hierarchy creation failed.
         */
        KdPrint(("timecard: subsystem hierarchy disabled, status 0x%08lx\n",
                 status));
    }
    return STATUS_SUCCESS;
}

BOOLEAN
TimeCardDisciplineAccessAllowed(PDEVICE_CONTEXT context,
                                WDFFILEOBJECT fileObject)
{
    BOOLEAN allowed;

    WdfWaitLockAcquire(context->RegisterLock, NULL);
    allowed = context->DisciplineOwner == NULL ||
              context->DisciplineOwner == fileObject;
    WdfWaitLockRelease(context->RegisterLock);
    return allowed;
}

NTSTATUS
TimeCardDisciplineLeaseControl(
    PDEVICE_CONTEXT context, WDFFILEOBJECT fileObject,
    const TIMECARD_DISCIPLINE_LEASE *request,
    TIMECARD_DISCIPLINE_LEASE *response)
{
    NTSTATUS status = STATUS_SUCCESS;

    if (request->Size != sizeof(*request) || request->Reserved0 != 0u ||
        request->Reserved[0] != 0u || request->Reserved[1] != 0u ||
        request->Action > TIMECARD_DISCIPLINE_LEASE_RELEASE) {
        return STATUS_INVALID_PARAMETER;
    }
    WdfWaitLockAcquire(context->RegisterLock, NULL);
    if (request->Action == TIMECARD_DISCIPLINE_LEASE_ACQUIRE) {
        if (context->DisciplineOwner != NULL &&
            context->DisciplineOwner != fileObject) {
            status = STATUS_DEVICE_BUSY;
        } else {
            context->DisciplineOwner = fileObject;
        }
    } else if (request->Action == TIMECARD_DISCIPLINE_LEASE_RELEASE) {
        if (context->DisciplineOwner != fileObject) {
            status = context->DisciplineOwner == NULL ?
                STATUS_SUCCESS : STATUS_ACCESS_DENIED;
        } else {
            TimeCardPhaseDisableLocked(context);
            context->DisciplineOwner = NULL;
        }
    }
    RtlZeroMemory(response, sizeof(*response));
    response->Size = sizeof(*response);
    response->Action = request->Action;
    if (context->DisciplineOwner != NULL)
        response->Flags |= TIMECARD_DISCIPLINE_LEASE_ACTIVE;
    if (context->DisciplineOwner == fileObject)
        response->Flags |= TIMECARD_DISCIPLINE_LEASE_OWNER;
    WdfWaitLockRelease(context->RegisterLock);
    return status;
}

VOID
TimeCardEvtFileCleanup(WDFFILEOBJECT fileObject)
{
    PDEVICE_CONTEXT context = DeviceGetContext(
        WdfFileObjectGetDevice(fileObject));

    WdfWaitLockAcquire(context->RegisterLock, NULL);
    if (context->DisciplineOwner == fileObject) {
        /*
         * Keep capture disarm and ownership release under the same lock.  A
         * newly acquiring service can therefore never be disabled by cleanup
         * from the previous (possibly crashed) owner.
         */
        TimeCardPhaseDisableLocked(context);
        context->DisciplineOwner = NULL;
    }
    WdfWaitLockRelease(context->RegisterLock);
}

/* The revision-02 interface has a 32-bit BAR0 and a 64-entry MSI-X table.
 * Inspect PCI configuration through the bus driver before the first MMIO. */
static NTSTATUS
TimeCardReadWiwiBar(WDFDEVICE device, PULONG bar)
{
    BUS_INTERFACE_STANDARD bus;
    PCI_COMMON_CONFIG cfg = {0};
    const UCHAR *bytes = (const UCHAR *)&cfg;
    ULONG length, pos, hops;
    NTSTATUS status = WdfFdoQueryForInterface(
        device, &GUID_BUS_INTERFACE_STANDARD, (PINTERFACE)&bus,
        sizeof(bus), 1, NULL);

    if (!NT_SUCCESS(status))
        return status;
    length = bus.GetBusData(bus.Context, PCI_WHICHSPACE_CONFIG,
                            &cfg, 0, sizeof(cfg));
    bus.InterfaceDereference(bus.Context);
    if (length != sizeof(cfg) || cfg.VendorID != 0x2163 ||
        cfg.DeviceID != 0x1008 || cfg.RevisionID != 2 ||
        (cfg.HeaderType & ~PCI_MULTIFUNCTION) != PCI_DEVICE_TYPE ||
        cfg.BaseClass != 0x05 || cfg.SubClass != 0x80 || cfg.ProgIf != 0 ||
        cfg.u.type0.SubVendorID != 0x10ee || cfg.u.type0.SubSystemID != 7 ||
        (cfg.u.type0.BaseAddresses[0] & 7u) != 0 ||
        !(cfg.Status & PCI_STATUS_CAPABILITIES_LIST))
        return STATUS_DEVICE_CONFIGURATION_ERROR;

    pos = cfg.u.type0.CapabilitiesPtr;
    for (hops = 0; hops < 48 && pos >= PCI_COMMON_HDR_LENGTH &&
         pos <= sizeof(cfg) - 4 && (pos & 3u) == 0; ++hops) {
        if (bytes[pos] == PCI_CAPABILITY_ID_MSIX) {
            USHORT control;
            ULONG table, pba;

            if (pos > sizeof(cfg) - 12)
                break;
            RtlCopyMemory(&control, bytes + pos + 2, sizeof(control));
            RtlCopyMemory(&table, bytes + pos + 4, sizeof(table));
            RtlCopyMemory(&pba, bytes + pos + 8, sizeof(pba));
            if ((control & 0x7ffu) != 63 || table != 0x2000 || pba != 0x1808)
                break;
            *bar = cfg.u.type0.BaseAddresses[0] & ~0xfu;
            return STATUS_SUCCESS;
        }
        pos = bytes[pos + 1];
    }
    return STATUS_DEVICE_CONFIGURATION_ERROR;
}

static NTSTATUS
TimeCardSetWiwiIrqGate(PDEVICE_CONTEXT context, ULONG mask)
{
    volatile ULONG *gate;
    if (context->BoardProfile != TIMECARD_BOARD_WIWI)
        return STATUS_SUCCESS;
    gate = (volatile ULONG *)(context->Bar0Base + TIMECARD_WIWI_IRQ_ENABLE);
    /* LiteX places inputs 63:32 first. Windows polls XIIC and owns no SPI ISR. */
    WRITE_REGISTER_ULONG(gate + 1, 0);
    WRITE_REGISTER_ULONG(gate, mask);
    if (READ_REGISTER_ULONG(gate) != mask || READ_REGISTER_ULONG(gate + 1) != 0)
        return STATUS_DEVICE_HARDWARE_ERROR;
    return STATUS_SUCCESS;
}

static NTSTATUS
TimeCardAdvaBar0(WDFDEVICE device, PDEVICE_CONTEXT context, ULONGLONG *address)
{
    BUS_INTERFACE_STANDARD bus;
    PCI_COMMON_CONFIG cfg = {0};
    ULONG bytes, low;
    NTSTATUS status = WdfFdoQueryForInterface(device, &GUID_BUS_INTERFACE_STANDARD,
        (PINTERFACE)&bus, sizeof(bus), 1, NULL);
    if (!NT_SUCCESS(status))
        return status;
    bytes = bus.GetBusData(bus.Context, PCI_WHICHSPACE_CONFIG, &cfg, 0, PCI_COMMON_HDR_LENGTH);
    bus.InterfaceDereference(bus.Context);
    low = cfg.u.type0.BaseAddresses[0];
    if (bytes != PCI_COMMON_HDR_LENGTH || cfg.VendorID != 0xad5a ||
        cfg.DeviceID != context->PciDeviceId ||
        (cfg.HeaderType & ~PCI_MULTIFUNCTION) != PCI_DEVICE_TYPE || (low & 3u))
        return STATUS_DEVICE_CONFIGURATION_ERROR;
    *address = low & ~0xfull;
    if (low & 4u)
        *address |= (ULONGLONG)cfg.u.type0.BaseAddresses[1] << 32;
    return *address ? STATUS_SUCCESS : STATUS_DEVICE_CONFIGURATION_ERROR;
}

NTSTATUS
TimeCardEvtPrepareHardware(WDFDEVICE device, WDFCMRESLIST resourcesRaw,
                           WDFCMRESLIST resourcesTranslated)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);
    PHYSICAL_ADDRESS barStart;
    ULONG barLength = 0;
    ULONG wiwiRawBar = 0;
    ULONGLONG advaBar = 0;
    ULONG i;
    NTSTATUS status;

    if (TIMECARD_IS_ADVA(context)) {
        status = TimeCardAdvaBar0(device, context, &advaBar);
        if (!NT_SUCCESS(status))
            return status;
    }
    barStart.QuadPart = 0;
    context->InterruptMessages =
        TimeCardCountInterruptMessages(resourcesRaw, resourcesTranslated);

    if (context->BoardProfile == TIMECARD_BOARD_WIWI) {
        status = TimeCardReadWiwiBar(device, &wiwiRawBar);
        if (!NT_SUCCESS(status))
            return status;
    }
    for (i = 0; i < WdfCmResourceListGetCount(resourcesTranslated); ++i) {
        PCM_PARTIAL_RESOURCE_DESCRIPTOR descriptor;

        descriptor = WdfCmResourceListGetDescriptor(resourcesTranslated, i);
        if (TIMECARD_IS_ADVA(context)) {
            PCM_PARTIAL_RESOURCE_DESCRIPTOR raw = WdfCmResourceListGetDescriptor(resourcesRaw, i);
            if (!raw || !descriptor || raw->Type != CmResourceTypeMemory ||
                (ULONGLONG)raw->u.Memory.Start.QuadPart != advaBar ||
                descriptor->Type != CmResourceTypeMemory ||
                raw->u.Memory.Length != descriptor->u.Memory.Length)
                continue;
        }
        if (context->BoardProfile == TIMECARD_BOARD_WIWI) {
            PCM_PARTIAL_RESOURCE_DESCRIPTOR raw =
                WdfCmResourceListGetDescriptor(resourcesRaw, i);

            if (raw == NULL || descriptor == NULL)
                return STATUS_DEVICE_CONFIGURATION_ERROR;
            if (descriptor->Type == CmResourceTypeInterrupt &&
                (raw->Type != CmResourceTypeInterrupt ||
                 ((raw->Flags ^ descriptor->Flags) & CM_RESOURCE_INTERRUPT_MESSAGE) ||
                 ((raw->Flags & CM_RESOURCE_INTERRUPT_MESSAGE) &&
                  raw->u.MessageInterrupt.Raw.MessageCount != 1)))
                return STATUS_DEVICE_CONFIGURATION_ERROR;
            if (raw->Type != CmResourceTypeMemory ||
                raw->u.Memory.Start.QuadPart != wiwiRawBar ||
                raw->u.Memory.Length != TIMECARD_WIWI_BAR_LENGTH)
                continue;
        }
        if (descriptor != NULL && descriptor->Type == CmResourceTypeMemory &&
            descriptor->u.Memory.Length > barLength) {
            barStart = descriptor->u.Memory.Start;
            barLength = descriptor->u.Memory.Length;
        }
    }

    if (context->BoardProfile == TIMECARD_BOARD_WIWI &&
        (barLength != TIMECARD_WIWI_BAR_LENGTH ||
         context->InterruptMessages > 64))
        return STATUS_DEVICE_CONFIGURATION_ERROR;
    if (barLength == 0)
        return STATUS_DEVICE_CONFIGURATION_ERROR;

    context->Bar0Base = (volatile UCHAR *)MmMapIoSpaceEx(
        barStart, barLength, PAGE_READWRITE | PAGE_NOCACHE);
    if (context->Bar0Base == NULL)
        return STATUS_INSUFFICIENT_RESOURCES;
    context->Bar0Length = barLength;

    status = TimeCardSetWiwiIrqGate(context, 0);
    if (NT_SUCCESS(status))
        status = TimeCardSelectLayout(context);
    if (!NT_SUCCESS(status)) {
        MmUnmapIoSpace((PVOID)context->Bar0Base, context->Bar0Length);
        context->Bar0Base = NULL;
        context->Bar0Length = 0;
        return status;
    }
    if (TIMECARD_IS_ADVA(context)) {
        context->HardwareReady = TRUE;
        return STATUS_SUCCESS;
    }
    /* Mask every trusted timestamp source before any MSI/MSI-X object is
     * connected.  Operator-requested channels are restored on D0 entry. */
    TimeCardTimestampInitialize(context);
    TimeCardSignalInterruptInitialize(context);
    status = TimeCardCreateUartInterrupts(
        context, resourcesRaw, resourcesTranslated);
    if (!NT_SUCCESS(status)) {
        /* A partially created set belongs to KMDF until ReleaseHardware.
         * Do not start with those interrupts connected in polling mode. */
        if (context->BoardProfile == TIMECARD_BOARD_WIWI ||
            context->UartInterruptCount != 0)
            return status; /* ReleaseHardware tears down the prepared mapping. */
        /* UART access remains available through the bounded polling path. */
        context->UartInterruptCount = 0;
        KdPrint(("timecard: UART interrupt capture unavailable, status 0x%08lx\n",
                 status));
    }

    context->HardwareReady = TRUE;
    KdPrint(("timecard: PCI %04x:%04x revision 0x%02x, BAR length 0x%lx, "
             "%lu interrupt message(s), layout %lu, clock offset 0x%lx\n",
             context->PciVendorId, context->PciDeviceId,
             context->PciRevision,
             context->Bar0Length, context->InterruptMessages,
             context->Layout,
             context->ClockOffset));
    return STATUS_SUCCESS;
}

NTSTATUS
TimeCardEvtReleaseHardware(WDFDEVICE device,
                           WDFCMRESLIST resourcesTranslated)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);
    ULONG i;

    UNREFERENCED_PARAMETER(resourcesTranslated);
    /* D0Exit quiesces the cores while registers are accessible. At resource
     * release the PCI function can already be powered off or removed. */
    context->HardwareReady = FALSE;
    TimeCardResetInterruptState(context);
    context->Regs = NULL;
    context->PpsMaster = NULL;
    context->PpsSlave = NULL;
    context->IrigMaster = NULL;
    context->IrigSlave = NULL;
    context->DcfMaster = NULL;
    context->DcfSlave = NULL;
    context->IrigMasterRouteManaged = FALSE;
    context->IrigSlaveRouteManaged = FALSE;
    context->DcfMasterRouteManaged = FALSE;
    context->DcfSlaveRouteManaged = FALSE;
    context->FpgaContractImageVersion = 0u;
    context->FpgaContractCapabilities = 0u;
    context->Tod = NULL;
    context->NmeaOut = NULL;
    context->SmaMap1 = NULL;
    context->SmaMap2 = NULL;
    context->ArtSma = NULL;
    context->ArtBoardConfig = NULL;
    context->Mro50 = NULL;
    context->PhaseReference = NULL;
    context->PhaseOscillator = NULL;
    for (i = 0; i < TIMECARD_TIMESTAMP_COUNT; ++i)
        context->Timestamp[i] = NULL;
    context->I2c = NULL;
    context->Flash = NULL;
    context->FlashJedecId = 0;
    context->FlashCapacity = 0;
    context->FlashFifoDepth = 0;
    for (i = 0; i < TIMECARD_SIGNAL_COUNT; ++i) {
        context->Signal[i] = NULL;
        context->Frequency[i] = NULL;
    }
    for (i = 0; i < TIMECARD_UART_COUNT; ++i)
        context->Uart[i] = NULL;
    if (context->Bar0Base != NULL) {
        MmUnmapIoSpace((PVOID)context->Bar0Base, context->Bar0Length);
        context->Bar0Base = NULL;
        context->Bar0Length = 0;
    }
    return STATUS_SUCCESS;
}

NTSTATUS
TimeCardEvtInterruptsEnabled(WDFDEVICE device, WDF_POWER_DEVICE_STATE previousState)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);
    TIMECARD_UART_CONFIG uartConfig;
    ULONG savedUarts = context->SavedUarts;
    ULONG port;
    NTSTATUS status;

    UNREFERENCED_PARAMETER(previousState);
    context->InterruptsConnected = TRUE;

    if (context->BoardProfile == TIMECARD_BOARD_WIWI) {
        status = TimeCardSetWiwiIrqGate(context, 0);
        if (!NT_SUCCESS(status))
            goto RestoreFailed;
    }
    for (port = 0; port < TIMECARD_UART_COUNT; ++port) {
        if (savedUarts & (1u << port)) {
            /* PnP can grant fewer vectors on this start. */
            if (!TimeCardUartHasInterrupt(context, port))
                context->SavedUartState[port].InterruptEnable = 0;
            status = TimeCardUartRestoreHardware(
                context, port, &context->SavedUartState[port]);
            if (!NT_SUCCESS(status))
                goto RestoreFailed;
        }
    }
    if (context->BoardProfile == TIMECARD_BOARD_ART) {
        /*
         * ART board-config bit zero selects the direct FPGA mRO-50 bridge
         * used by oscillatord; bit one routes the optional diagnostic UART
         * and makes the direct fine/coarse bridge stop responding. Linux
         * leaves this bit clear for normal discipline and changes it only
         * when an operator explicitly requests the serial route.
         */
        if (context->ArtBoardConfig != NULL) {
            WdfWaitLockAcquire(context->RegisterLock, NULL);
            WRITE_REGISTER_ULONG((PULONG)context->ArtBoardConfig, 0u);
            WdfWaitLockRelease(context->RegisterLock);
        }

        /*
         * Unlike the Meta/Celestica resources, Linux deliberately provides
         * no fixed baud for the ART GNSS UART. Preserve the gateware divisor
         * so cards populated with different receiver images remain usable.
         */
        if (!(savedUarts & (1u << TIMECARD_UART_MAC))) {
            uartConfig.Port = TIMECARD_UART_MAC;
            uartConfig.Baud = 9600u;
            status = TimeCardUartConfigure(context, &uartConfig);
            if (!NT_SUCCESS(status)) {
                KdPrint(("timecard: ART mRO-50 UART initialization unavailable, "
                         "status 0x%08lx\n", status));
            }
        }
    }
    TimeCardPhaseResume(context);
    TimeCardTimestampPowerUp(context);
    TimeCardSignalInterruptPowerUp(context);
    status = TimeCardSetWiwiIrqGate(context, context->WiwiIrqMask);
    if (NT_SUCCESS(status)) {
        context->SavedUarts = 0;
        return STATUS_SUCCESS;
    }

RestoreFailed:
    (VOID)TimeCardSetWiwiIrqGate(context, 0);
    TimeCardUartDisableInterrupts(context);
    TimeCardTimestampPowerDown(context);
    TimeCardSignalInterruptPowerDown(context);
    TimeCardPhaseSuspend(context);
    context->InterruptsConnected = FALSE;
    return status;
}

NTSTATUS
TimeCardEvtInterruptsDisabling(WDFDEVICE device, WDF_POWER_DEVICE_STATE targetState)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);
    ULONG port;
    NTSTATUS status = TimeCardSetWiwiIrqGate(context, 0);

    /* Save and mask the sources while their handlers are still connected.
     * UART divisor access is synchronized with its ISR in serial.c. */
    context->SavedUarts = 0;
    if (targetState != WdfPowerDeviceD3Final) {
        for (port = 0; port < TIMECARD_UART_COUNT; ++port) {
            if (context->Uart[port] != NULL &&
                NT_SUCCESS(TimeCardUartSnapshotHardware(
                    context, port, &context->SavedUartState[port])))
                context->SavedUarts |= 1u << port;
        }
    }
    TimeCardUartDisableInterrupts(context);
    TimeCardTimestampPowerDown(context);
    TimeCardSignalInterruptPowerDown(context);
    TimeCardPhaseSuspend(context);
    context->InterruptsConnected = FALSE;
    return status;
}

NTSTATUS
TimeCardEvtD0Entry(WDFDEVICE device, WDF_POWER_DEVICE_STATE previousState)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);
    NTSTATUS status;

    UNREFERENCED_PARAMETER(previousState);
    context->InterruptsConnected = FALSE;
    /* Keep sources masked until all framework interrupt objects connect. */
    status = TimeCardSetWiwiIrqGate(context, 0);
    if (NT_SUCCESS(status))
        TimeCardUartDisableInterrupts(context);
    return status;
}

NTSTATUS
TimeCardEvtD0Exit(WDFDEVICE device, WDF_POWER_DEVICE_STATE targetState)
{
    PDEVICE_CONTEXT context = DeviceGetContext(device);

    UNREFERENCED_PARAMETER(targetState);
    context->InterruptsConnected = FALSE;
    /* Also quiesce a partially completed D0 entry on its failure path. */
    (VOID)TimeCardSetWiwiIrqGate(context, 0);
    TimeCardUartDisableInterrupts(context);
    TimeCardTimestampPowerDown(context);
    TimeCardSignalInterruptPowerDown(context);
    TimeCardPhaseSuspend(context);
    return STATUS_SUCCESS;
}
