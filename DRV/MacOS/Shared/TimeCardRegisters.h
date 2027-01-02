/* SPDX-License-Identifier: BSD-3-Clause */

#ifndef TIMECARD_REGISTERS_H
#define TIMECARD_REGISTERS_H

#include <stdbool.h>
#include <stdint.h>

#include "TimeCardABI.h"

#define TIMECARD_PCI_MATCH_STRING \
    "0x04001d9b 0x100818d4 0xa0001ad7 0x0400ad5a 0x0410ad5a 0x0420ad5a 0x10082163"

enum {
    kTimeCardPCIMatchFacebook = 0x04001d9b,
    kTimeCardPCIMatchCelestica = 0x100818d4,
    kTimeCardPCIMatchOroliaART = 0xa0001ad7,
    kTimeCardPCIMatchADVA = 0x0400ad5a,
    kTimeCardPCIMatchADVAX2 = 0x0420ad5a,
    kTimeCardPCIMatchADVAX1 = 0x0410ad5a,
    kTimeCardPCIMatchWiWi = 0x10082163
};

enum {
    kTimeCardClockControl = 0x00,
    kTimeCardClockStatus = 0x04,
    kTimeCardClockSelect = 0x08,
    kTimeCardClockVersion = 0x0c,
    kTimeCardClockTimeNanoseconds = 0x10,
    kTimeCardClockTimeSeconds = 0x14,
    kTimeCardClockAdjustNanoseconds = 0x20,
    kTimeCardClockAdjustSeconds = 0x24,

    kTimeCardTodStatus = 0x04,
    kTimeCardTodVersion = 0x0c,
    kTimeCardTodUtcStatus = 0x30,
    kTimeCardTodLeap = 0x34,
    kTimeCardTodGnssStatus = 0x40,
    kTimeCardTodSatellites = 0x44
};

enum {
    kTimeCardSMAEnable = 0x8000u,
    kTimeCardSMASelectMask = 0x7fffu,
    kTimeCardSMARegisterLength = 0x08u
};

enum {
    kTimeCardUARTRegisterLength = 0x20u,
    kTimeCardI2CRegisterLength = 0x00010000u,
    kTimeCardLEDAddressMin = 0x34u,
    kTimeCardLEDAddressMax = 0x37u,
    kTimeCardLEDMaxGlobalCurrent = 128u,
    kTimeCardLEDOutputMask = (1u << 18) - 1u,
    kTimeCardI2CMuxAddress = 0x70u,
    kTimeCardI2CMuxChannelSensors = 1u << 1,
    kTimeCardI2CMuxChannelMask = 0x0fu
};

enum {
    kTimeCardClockEnable = 1u << 0,
    kTimeCardClockAdjustTime = 1u << 1,
    kTimeCardClockAdjustOffset = 1u << 2,
    kTimeCardClockAdjustDrift = 1u << 3,
    kTimeCardClockAdjustServo = 1u << 8,
    kTimeCardClockReadRequest = 1u << 30,
    kTimeCardClockReadDone = 1u << 31,
    kTimeCardClockTransientMask =
        kTimeCardClockAdjustTime | kTimeCardClockAdjustOffset |
        kTimeCardClockAdjustDrift | kTimeCardClockAdjustServo |
        kTimeCardClockReadRequest | kTimeCardClockReadDone,
    kTimeCardClockRegisterSource = 0xfeu
};

enum {
    kTimeCardClockVersionStatus = (1u << 24) | (2u << 16),
    kTimeCardTODVersionStatus = (1u << 24) | (2u << 16)
};

typedef struct TimeCardRegisterMap {
    uint32_t boardProfile;
    uint32_t layout;
    uint32_t capabilities;
    uint32_t reserved;
    uint64_t clockOffset;
    uint64_t todOffset;
    uint64_t uartOffsets[4];
    uint64_t smaMap1Offset;
    uint64_t smaMap2Offset;
    uint64_t artSMAOffset;
    uint64_t i2cOffset;
    uint64_t requiredBarSize;
} TimeCardRegisterMap;

static inline uint32_t
TimeCardPCIPrimaryMatch(uint16_t vendorID, uint16_t deviceID)
{
    return ((uint32_t)deviceID << 16) | vendorID;
}

static inline uint32_t
TimeCardBoardProfileForDevice(uint16_t vendorID, uint16_t deviceID)
{
    switch (TimeCardPCIPrimaryMatch(vendorID, deviceID)) {
    case kTimeCardPCIMatchFacebook:
        return kTimeCardBoardFacebook;
#if !defined(TIMECARD_META_ONLY)
    case kTimeCardPCIMatchCelestica:
        return kTimeCardBoardCelestica;
    case kTimeCardPCIMatchOroliaART:
        return kTimeCardBoardOroliaART;
    case kTimeCardPCIMatchADVA:
        return kTimeCardBoardADVA;
    case kTimeCardPCIMatchADVAX1:
        return kTimeCardBoardADVAX1;
    case kTimeCardPCIMatchADVAX2:
        return kTimeCardBoardADVAX2;
    case kTimeCardPCIMatchWiWi:
        return kTimeCardBoardWiWi;
#endif
    default:
        return kTimeCardBoardUnknown;
    }
}

static inline const char *
TimeCardBoardProfileName(uint32_t profile)
{
    switch (profile) {
    case kTimeCardBoardFacebook:
        return "Meta/Facebook";
    case kTimeCardBoardCelestica:
        return "Celestica R4006";
    case kTimeCardBoardOroliaART:
        return "Orolia/Safran ART";
    case kTimeCardBoardADVA:
        return "ADVA Time Card";
    case kTimeCardBoardADVAX1:
        return "ADVA Time Card X1";
    case kTimeCardBoardADVAX2:
        return "ADVA Time Card X2";
    case kTimeCardBoardWiWi:
        return "WiWi Time Card (Rev 02)";
    default:
        return "Unsupported";
    }
}

static inline const char *
TimeCardRegisterLayoutName(uint32_t layout)
{
    switch (layout) {
    case kTimeCardLayoutClassic:
        return "classic map";
    case kTimeCardLayoutLitePCIe:
        return "shifted LitePCIe map";
    case kTimeCardLayoutART:
        return "ART map";
    default:
        return "unknown map";
    }
}

static inline uint32_t
TimeCardMSIXVectorCount(uint16_t messageControl)
{
    return (uint32_t)(messageControl & 0x07ffu) + 1u;
}

static inline uint32_t
TimeCardConfiguredClockSource(uint32_t selectRegister)
{
    return selectRegister & 0xffu;
}

static inline uint32_t
TimeCardPersistentClockControl(uint32_t controlRegister)
{
    return controlRegister & ~kTimeCardClockTransientMask;
}

static inline uint32_t
TimeCardClockReadRequestControl(uint32_t controlRegister)
{
    return TimeCardPersistentClockControl(controlRegister) |
        kTimeCardClockReadRequest | kTimeCardClockEnable;
}

static inline uint32_t
TimeCardClockAdjustRequestControl(uint32_t controlRegister)
{
    return TimeCardPersistentClockControl(controlRegister) |
        kTimeCardClockAdjustTime | kTimeCardClockEnable;
}

static inline bool
TimeCardRangeFits(uint64_t barSize, uint64_t offset, uint64_t length)
{
    return offset <= barSize && length <= barSize - offset;
}

static inline bool
TimeCardRegisterMapFits(uint64_t barSize, const TimeCardRegisterMap *map)
{
    return map != NULL && map->layout != kTimeCardLayoutUnknown &&
        map->requiredBarSize != 0 &&
        (map->boardProfile != kTimeCardBoardWiWi || barSize == 0x04000000u) &&
        TimeCardRangeFits(barSize, 0, map->requiredBarSize);
}

static inline void
TimeCardRequireRange(TimeCardRegisterMap *map, uint64_t offset,
                     uint64_t length)
{
    const uint64_t end = offset + length;
    if (offset != 0 && end > map->requiredBarSize)
        map->requiredBarSize = end;
}

static inline TimeCardRegisterMap
TimeCardFacebookRegisterMap(bool useMSIX, uint32_t boardProfile)
{
    TimeCardRegisterMap map = {
        boardProfile, kTimeCardLayoutUnknown,
        kTimeCardCapabilityReadClock | kTimeCardCapabilitySetClock |
            kTimeCardCapabilityCrossTimestamp | kTimeCardCapabilityTOD |
            kTimeCardCapabilitySMA | kTimeCardCapabilityLED |
            kTimeCardCapabilityI2C | kTimeCardCapabilitySensors |
            kTimeCardCapabilityUART | kTimeCardCapabilityIMU,
        0, 0, 0, {0, 0, 0, 0}, 0, 0, 0, 0, 0
    };

    if (useMSIX) {
        map.layout = kTimeCardLayoutLitePCIe;
        map.clockOffset = 0x03000000u;
        map.todOffset = 0x03050000u;
        map.smaMap1Offset = 0x02140000u;
        map.smaMap2Offset = 0x02220000u;
        map.i2cOffset = 0x02150000u;
        map.uartOffsets[0] = 0x02161000u;
        map.uartOffsets[1] = 0x02171000u;
        map.uartOffsets[2] = 0x02181000u;
        map.uartOffsets[3] = 0x02191000u;
    } else {
        map.layout = kTimeCardLayoutClassic;
        map.clockOffset = 0x01000000u;
        map.todOffset = 0x01050000u;
        map.smaMap1Offset = 0x00140000u;
        map.smaMap2Offset = 0x00220000u;
        map.i2cOffset = 0x00150000u;
        map.uartOffsets[0] = 0x00161000u;
        map.uartOffsets[1] = 0x00171000u;
        map.uartOffsets[2] = 0x00181000u;
        map.uartOffsets[3] = 0x00191000u;
    }
    TimeCardRequireRange(&map, map.todOffset, kTimeCardTodVersion + 4u);
    TimeCardRequireRange(&map, map.smaMap1Offset, kTimeCardSMARegisterLength);
    TimeCardRequireRange(&map, map.smaMap2Offset, kTimeCardSMARegisterLength);
    TimeCardRequireRange(&map, map.i2cOffset, kTimeCardI2CRegisterLength);
    for (uint32_t port = 0; port < TIMECARD_UART_COUNT; ++port)
        TimeCardRequireRange(
            &map, map.uartOffsets[port], kTimeCardUARTRegisterLength);

    return map;
}

static inline TimeCardRegisterMap
TimeCardRegisterMapForDevice(uint16_t vendorID, uint16_t deviceID,
                             uint8_t revisionID,
                             uint32_t advertisedMSIXVectors)
{
    const uint32_t profile =
        TimeCardBoardProfileForDevice(vendorID, deviceID);
    TimeCardRegisterMap map = {
        profile, kTimeCardLayoutUnknown, 0, 0, 0, 0,
        {0, 0, 0, 0}, 0, 0, 0, 0, 0
    };

    if (profile == kTimeCardBoardFacebook ||
        profile == kTimeCardBoardCelestica) {
        /*
         * This repository's LitePCIe gateware publishes revision 02 and
         * relocates the standard timing windows by 0x02000000. Its MSI-X
         * table advertises 64 vectors. Classic images use revision 00/01 and
         * do not advertise a multi-vector MSI-X table. Reject inconsistent
         * tuples before MMIO rather than guessing a register map.
         */
        if (revisionID <= 1u && advertisedMSIXVectors <= 1u)
            return TimeCardFacebookRegisterMap(false, profile);
        if (revisionID == 2u && advertisedMSIXVectors > 32u &&
            advertisedMSIXVectors != UINT32_MAX)
            return TimeCardFacebookRegisterMap(true, profile);
        return map;
    }

    if (profile == kTimeCardBoardOroliaART) {
        map.layout = kTimeCardLayoutART;
        map.capabilities = kTimeCardCapabilityReadClock |
            kTimeCardCapabilitySetClock |
            kTimeCardCapabilityCrossTimestamp |
            kTimeCardCapabilitySMA |
            kTimeCardCapabilityUART;
        map.clockOffset = 0x01000000u;
        map.artSMAOffset = 0x003c0000u;
        map.uartOffsets[0] = 0x00161000u;
        map.uartOffsets[2] = 0x00190000u;
        TimeCardRequireRange(
            &map, map.clockOffset, kTimeCardClockAdjustSeconds + 4u);
        TimeCardRequireRange(
            &map, map.artSMAOffset, TIMECARD_SMA_COUNT * sizeof(uint32_t));
        for (uint32_t port = 0; port < TIMECARD_UART_COUNT; ++port)
            TimeCardRequireRange(
                &map, map.uartOffsets[port], kTimeCardUARTRegisterLength);
        return map;
    }

    if (profile == kTimeCardBoardADVAX2) {
        map.layout = kTimeCardLayoutClassic;
        map.capabilities = kTimeCardCapabilityReadClock | kTimeCardCapabilityCrossTimestamp;
        map.clockOffset = 0x01000000u;
        TimeCardRequireRange(&map, map.clockOffset, kTimeCardClockAdjustSeconds + 4u);
        return map;
    }

    if (profile == kTimeCardBoardADVA ||
        profile == kTimeCardBoardADVAX1) {
        /* ADVA uses the original common clock/ToD map even with MSI-X. */
        map.layout = kTimeCardLayoutClassic;
        map.capabilities = kTimeCardCapabilityReadClock |
            kTimeCardCapabilitySetClock |
            kTimeCardCapabilityCrossTimestamp | kTimeCardCapabilityTOD |
            kTimeCardCapabilitySMA | kTimeCardCapabilityLED |
            kTimeCardCapabilityI2C | kTimeCardCapabilitySensors |
            kTimeCardCapabilityUART;
        map.clockOffset = 0x01000000u;
        map.todOffset = 0x01050000u;
        map.smaMap1Offset = 0x00140000u;
        map.smaMap2Offset = 0x00220000u;
        map.i2cOffset = 0x00150000u;
        map.uartOffsets[0] = 0x00161000u;
        map.uartOffsets[2] = 0x00181000u;
        TimeCardRequireRange(&map, map.todOffset, kTimeCardTodVersion + 4u);
        TimeCardRequireRange(
            &map, map.smaMap1Offset, kTimeCardSMARegisterLength);
        TimeCardRequireRange(
            &map, map.smaMap2Offset, kTimeCardSMARegisterLength);
        TimeCardRequireRange(&map, map.i2cOffset, kTimeCardI2CRegisterLength);
        for (uint32_t port = 0; port < TIMECARD_UART_COUNT; ++port)
            TimeCardRequireRange(
                &map, map.uartOffsets[port], kTimeCardUARTRegisterLength);
    }
    return map;
}

/* WiWi shares device 1008 with Celestica but has a distinct PCI function.
 * Require the complete revision 02 configuration before enabling any MMIO.
 * The generic four-argument resolver deliberately returns an unknown layout. */
typedef struct {
    uint32_t classRevision, subsystem, bar0, table, pendingBits;
    uint8_t headerType;
} TimeCardWiWiConfig;

static inline TimeCardRegisterMap
TimeCardWiWiRegisterMap(uint16_t vendor, uint16_t device, uint8_t revision,
                        uint32_t vectors, uint64_t barSize,
                        const TimeCardWiWiConfig *config)
{
    TimeCardRegisterMap map = {};
    if (!config || TimeCardPCIPrimaryMatch(vendor, device) != kTimeCardPCIMatchWiWi ||
        revision != 2u || config->classRevision != 0x05800002u ||
        (config->headerType & 0x7fu) != 0 || config->subsystem != 0x000710eeu ||
        (config->bar0 & 7u) != 0 || barSize != 0x04000000u ||
        vectors != 64u || config->table != 0x2000u || config->pendingBits != 0x1808u)
        return map;
    map = TimeCardFacebookRegisterMap(true, kTimeCardBoardWiWi);
    map.requiredBarSize = barSize;
    return map;
}

static inline bool
TimeCardIsR4006(uint32_t board)
{
    return board == kTimeCardBoardCelestica || board == kTimeCardBoardWiWi;
}

static inline bool
TimeCardWiWiNeedsIdentity(uint64_t selector)
{
    return (selector >= kTimeCardMethodLEDQuery && selector <= kTimeCardMethodSensorQuery)
        || selector == kTimeCardMethodIMUQuery;
}

static inline bool
TimeCardIsR4006Identity(const uint8_t *id)
{
    return id && id[0] == 'R' && id[1] == '4' && id[2] == '0' &&
        id[3] == '0' && id[4] == '6';
}

static inline uint32_t
TimeCardWiWiLEDIndex(uint32_t logical)
{
    /* Revision 02 front panel order from the Windows WiWi driver. */
    static const uint8_t physical[] = {4, 5, 2, 3, 0, 1};
    return logical < TIMECARD_LED_COUNT ? physical[logical] : UINT32_MAX;
}

static inline bool
TimeCardRegisterMapHasTOD(const TimeCardRegisterMap *map)
{
    return map != NULL && map->todOffset != 0;
}

static inline bool TimeCardAdvaTiming(uint32_t board)
{
    return board == kTimeCardBoardADVAX1 || board == kTimeCardBoardADVAX2;
}

static inline uint64_t
TimeCardPPSOffset(const TimeCardRegisterMap *map, uint64_t barSize, uint32_t core)
{
    if (map && TimeCardAdvaTiming(map->boardProfile)) {
        if (map->layout != kTimeCardLayoutClassic ||
            (core != 2 && !(core == 1 && map->boardProfile == kTimeCardBoardADVAX1))) return 0;
        const uint64_t offset = core == 1 ? 0x01030000u : 0x01040000u;
        return TimeCardRangeFits(barSize, offset, 0x24) ? offset : 0;
    }
    /* PPS is a versioned core at these addresses in both published Meta/
     * R4006 block designs. ART and original ADVA contracts remain unverified.
     * This permits a version query, not unconditional field reads or writes.
     */
    if (!map || core < 1 || core > 2 ||
        (map->boardProfile != kTimeCardBoardFacebook && !TimeCardIsR4006(map->boardProfile)) ||
        (map->layout != kTimeCardLayoutClassic && map->layout != kTimeCardLayoutLitePCIe)) return 0;
    const uint64_t offset = (map->layout == kTimeCardLayoutLitePCIe ? 0x03030000ull : 0x01030000ull) + (core - 1) * 0x10000ull;
    return TimeCardRangeFits(barSize, offset, 0x24) ? offset : 0;
}

static inline uint64_t
TimeCardFrequencyOffset(const TimeCardRegisterMap *map, uint64_t barSize,
                         uint32_t counter)
{
    /* Versionless cores: the original classic TimeCard design omits them.
     * Revision-02 LitePCIe has all four in its published block design.
     * Classic/ART/ADVA need an exact-image presence contract before any probe.
     */
    if (map == NULL || counter < 1 || counter > TIMECARD_FREQUENCY_COUNT ||
        map->layout != kTimeCardLayoutLitePCIe ||
        (map->boardProfile != kTimeCardBoardFacebook &&
         !TimeCardIsR4006(map->boardProfile)))
        return 0;
    const uint64_t offset = 0x03200000ull + (counter - 1) * 0x10000ull;
    return TimeCardRangeFits(barSize, offset, 8) ? offset : 0;
}

static inline uint32_t
TimeCardClockSourceBit(uint32_t source)
{
    if (source <= 6u) return 1u << source;
    if (source == 0xfeu) return 1u << 30;
    if (source == 0xffu) return 1u << 31;
    return 0;
}

static inline uint32_t
TimeCardClockSourceMask(const TimeCardRegisterMap *map, uint32_t version)
{
    if (map == NULL || map->boardProfile == kTimeCardBoardADVAX2 ||
        map->layout == kTimeCardLayoutUnknown ||
        version < 0x01020000u || (version >> 24) > 2u)
        return 0;
    uint32_t mask = 0x3fu | (1u << 30) | (1u << 31);
    if (!TimeCardRegisterMapHasTOD(map)) mask &= ~(1u << 1);
    if (version >= 0x01080000u) mask |= 1u << 6;
    /* NTP, SyncE, and dynamic sources require synthesis contracts. */
    return mask;
}

static inline bool
TimeCardRegisterMapHasTODTelemetry(const TimeCardRegisterMap *map,
                                   uint64_t barSize)
{
    return TimeCardRegisterMapHasTOD(map) &&
        TimeCardRangeFits(
            barSize, map->todOffset, kTimeCardTodSatellites + 4u);
}

static inline bool
TimeCardRegisterMapHasSMA(const TimeCardRegisterMap *map)
{
    return map != NULL &&
        ((map->smaMap1Offset != 0 && map->smaMap2Offset != 0) ||
         map->artSMAOffset != 0);
}

static inline bool
TimeCardRegisterMapHasLED(const TimeCardRegisterMap *map)
{
    return map != NULL && map->i2cOffset != 0;
}

static inline bool
TimeCardRegisterMapHasI2C(const TimeCardRegisterMap *map)
{
    return map != NULL && map->i2cOffset != 0;
}

static inline bool
TimeCardRegisterMapHasUARTPort(const TimeCardRegisterMap *map, uint32_t port)
{
    return map != NULL && port < TIMECARD_UART_COUNT &&
        map->uartOffsets[port] != 0;
}

static inline bool
TimeCardRegisterMapHasUART(const TimeCardRegisterMap *map)
{
    if (map == NULL)
        return false;
    for (uint32_t port = 0; port < TIMECARD_UART_COUNT; ++port) {
        if (TimeCardRegisterMapHasUARTPort(map, port))
            return true;
    }
    return false;
}

#endif /* TIMECARD_REGISTERS_H */
