/* SPDX-License-Identifier: BSD-3-Clause */

#include <cassert>
#include <cstdint>
#include <cstring>

#include "TimeCardRegisters.h"

static void
AssertExactBarBoundary(const TimeCardRegisterMap &map)
{
    assert(map.requiredBarSize != 0);
    assert(TimeCardRegisterMapFits(map.requiredBarSize, &map));
    assert(!TimeCardRegisterMapFits(map.requiredBarSize - 1, &map));
}

static void
AssertDriverAccessesFit(const TimeCardRegisterMap &map)
{
    const uint64_t clockRegisters[] = {
        kTimeCardClockControl,
        kTimeCardClockStatus,
        kTimeCardClockSelect,
        kTimeCardClockVersion,
        kTimeCardClockTimeNanoseconds,
        kTimeCardClockTimeSeconds,
        kTimeCardClockAdjustNanoseconds,
        kTimeCardClockAdjustSeconds,
    };
    for (uint64_t registerOffset : clockRegisters) {
        assert(TimeCardRangeFits(map.requiredBarSize,
                                 map.clockOffset + registerOffset, 4));
    }

    if (TimeCardRegisterMapHasTOD(&map)) {
        assert(TimeCardRangeFits(map.requiredBarSize,
                                 map.todOffset + kTimeCardTodStatus, 4));
        assert(TimeCardRangeFits(map.requiredBarSize,
                                 map.todOffset + kTimeCardTodVersion, 4));
    }
    if (TimeCardRegisterMapHasI2C(&map)) {
        assert(TimeCardRangeFits(map.requiredBarSize,
                                 map.i2cOffset, kTimeCardI2CRegisterLength));
    }
    if (TimeCardRegisterMapHasUART(&map)) {
        for (uint32_t port = 0; port < TIMECARD_UART_COUNT; ++port) {
            if (TimeCardRegisterMapHasUARTPort(&map, port)) {
                assert(TimeCardRangeFits(
                    map.requiredBarSize, map.uartOffsets[port],
                    kTimeCardUARTRegisterLength));
            }
        }
    }
}

int main()
{
    assert(TimeCardMSIXVectorCount(0x0000) == 1);
    assert(TimeCardMSIXVectorCount(0x003f) == 64);
    assert(TimeCardMSIXVectorCount(0xffff) == 2048);
    assert(std::strcmp(TIMECARD_PCI_MATCH_STRING,
                       "0x04001d9b 0x100818d4 0xa0001ad7 "
                       "0x0400ad5a 0x0410ad5a 0x0420ad5a 0x10082163") == 0);
    assert(TimeCardPCIPrimaryMatch(0x1d9b, 0x0400) ==
           kTimeCardPCIMatchFacebook);
    assert(TimeCardPCIPrimaryMatch(0x18d4, 0x1008) ==
           kTimeCardPCIMatchCelestica);
    assert(TimeCardPCIPrimaryMatch(0x1ad7, 0xa000) ==
           kTimeCardPCIMatchOroliaART);
    assert(TimeCardPCIPrimaryMatch(0xad5a, 0x0400) ==
           kTimeCardPCIMatchADVA);
    assert(TimeCardPCIPrimaryMatch(0xad5a, 0x0410) ==
           kTimeCardPCIMatchADVAX1);
    assert(TimeCardConfiguredClockSource(0x000000feu) == 0xfeu);
    assert(TimeCardConfiguredClockSource(0x00ff0003u) == 0x03u);

    const uint32_t persistentControl = 0x000f0001u;
    const uint32_t controlWithTransients =
        persistentControl | kTimeCardClockTransientMask;
    assert(TimeCardPersistentClockControl(controlWithTransients) ==
           persistentControl);
    assert(TimeCardClockReadRequestControl(controlWithTransients) ==
           (persistentControl | kTimeCardClockReadRequest));
    assert(TimeCardClockAdjustRequestControl(controlWithTransients) ==
           (persistentControl | kTimeCardClockAdjustTime));

    assert(TimeCardBoardProfileForDevice(0x1d9b, 0x0400) ==
           kTimeCardBoardFacebook);
    assert(TimeCardBoardProfileForDevice(0x18d4, 0x1008) ==
           kTimeCardBoardCelestica);
    assert(TimeCardBoardProfileForDevice(0x1ad7, 0xa000) ==
           kTimeCardBoardOroliaART);
    assert(TimeCardBoardProfileForDevice(0xad5a, 0x0400) ==
           kTimeCardBoardADVA);
    assert(TimeCardBoardProfileForDevice(0xad5a, 0x0410) ==
           kTimeCardBoardADVAX1);
    assert(TimeCardBoardProfileForDevice(0x1d9b, 0x0401) ==
           kTimeCardBoardUnknown);
    assert(TimeCardBoardProfileForDevice(0xffff, 0xffff) ==
           kTimeCardBoardUnknown);

    assert(TimeCardBoardProfileForDevice(0x2163, 0x1008) == kTimeCardBoardWiWi);
    assert(TimeCardRegisterMapForDevice(0x2163, 0x1008, 2, 64).layout == kTimeCardLayoutUnknown);
    const TimeCardWiWiConfig config = {0x05800002, 0x000710ee, 0xa0000000, 0x2000, 0x1808, 0};
    const auto resolve = [](const TimeCardWiWiConfig &c) {
        return TimeCardWiWiRegisterMap(0x2163, 0x1008, 2, 64, 0x04000000, &c);
    };
    const auto wiwi = resolve(config);
    assert(wiwi.boardProfile == kTimeCardBoardWiWi);
    assert(wiwi.layout == kTimeCardLayoutLitePCIe && wiwi.clockOffset == 0x03000000);
    const auto r4006 = TimeCardRegisterMapForDevice(0x18d4, 0x1008, 2, 64);
    assert(wiwi.capabilities == r4006.capabilities);
    assert(wiwi.clockOffset == r4006.clockOffset && wiwi.todOffset == r4006.todOffset);
    assert(wiwi.i2cOffset == r4006.i2cOffset && wiwi.smaMap1Offset == r4006.smaMap1Offset &&
           wiwi.smaMap2Offset == r4006.smaMap2Offset);
    assert(!memcmp(wiwi.uartOffsets, r4006.uartOffsets, sizeof(wiwi.uartOffsets)));
    AssertExactBarBoundary(wiwi);
    AssertDriverAccessesFit(wiwi);
    assert(!TimeCardRegisterMapFits(0x08000000, &wiwi));
    assert(TimeCardClockSourceMask(&wiwi, 0x01080000) == TimeCardClockSourceMask(&r4006, 0x01080000));
    for (unsigned i = 1; i <= 4; ++i) {
        assert(TimeCardFrequencyOffset(&wiwi, wiwi.requiredBarSize, i) ==
               TimeCardFrequencyOffset(&r4006, wiwi.requiredBarSize, i));
        assert(TimeCardPPSOffset(&wiwi, wiwi.requiredBarSize, i) ==
               TimeCardPPSOffset(&r4006, wiwi.requiredBarSize, i));
    }
    assert(TimeCardIsR4006(wiwi.boardProfile) && TimeCardIsR4006(r4006.boardProfile));
    const uint8_t id[] = "R4006", badId[] = "R4007";
    assert(TimeCardIsR4006Identity(id) && !TimeCardIsR4006Identity(badId));
    assert(!TimeCardIsR4006Identity(nullptr));
    for (unsigned i = 0; i < kTimeCardMethodCount; ++i)
        assert(TimeCardWiWiNeedsIdentity(i) == ((i >= 6 && i <= 13) || i == 22));
    const unsigned expectedLEDs[] = {4, 5, 2, 3, 0, 1};
    for (unsigned i = 0; i < TIMECARD_LED_COUNT; ++i)
        assert(TimeCardWiWiLEDIndex(i) == expectedLEDs[i]);
    assert(TimeCardWiWiLEDIndex(TIMECARD_LED_COUNT) == UINT32_MAX);
    assert(!TimeCardWiWiRegisterMap(0x18d4, 0x1008, 2, 64, 0x04000000, &config).layout);
    assert(!TimeCardWiWiRegisterMap(0x2163, 0x1009, 2, 64, 0x04000000, &config).layout);
    assert(!TimeCardWiWiRegisterMap(0x2163, 0x1008, 1, 64, 0x04000000, &config).layout);
    assert(!TimeCardWiWiRegisterMap(0x2163, 0x1008, 2, 63, 0x04000000, &config).layout);
    assert(!TimeCardWiWiRegisterMap(0x2163, 0x1008, 2, 64, 0x02000000, &config).layout);
    assert(!TimeCardWiWiRegisterMap(0x2163, 0x1008, 2, 64, 0x04000000, nullptr).layout);
    auto bad = config;
    bad.classRevision ^= 0x100; assert(!resolve(bad).layout);
    bad = config; bad.subsystem ^= 0x10000; assert(!resolve(bad).layout);
    bad = config; bad.bar0 |= 1; assert(!resolve(bad).layout);
    bad = config; bad.bar0 |= 4; assert(!resolve(bad).layout);
    bad = config; bad.table += 1; assert(!resolve(bad).layout);
    bad = config; bad.pendingBits -= 8; assert(!resolve(bad).layout);
    bad = config; bad.headerType = 1; assert(!resolve(bad).layout);

    const TimeCardRegisterMap facebookMSI =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 0, 0);
    assert(facebookMSI.boardProfile == kTimeCardBoardFacebook);
    assert(facebookMSI.layout == kTimeCardLayoutClassic);
    assert(facebookMSI.clockOffset == 0x01000000u);
    assert(facebookMSI.todOffset == 0x01050000u);
    assert(facebookMSI.uartOffsets[0] == 0x00161000u);
    assert(TimeCardRegisterMapHasTOD(&facebookMSI));
    assert((facebookMSI.capabilities & kTimeCardCapabilityTOD) != 0);
    assert(TimeCardRegisterMapHasLED(&facebookMSI));
    assert((facebookMSI.capabilities & kTimeCardCapabilityLED) != 0);
    assert(TimeCardRegisterMapHasI2C(&facebookMSI));
    assert((facebookMSI.capabilities & kTimeCardCapabilityI2C) != 0);
    assert((facebookMSI.capabilities & kTimeCardCapabilitySensors) != 0);
    assert((facebookMSI.capabilities & kTimeCardCapabilityUART) != 0);
    assert(TimeCardRegisterMapHasUART(&facebookMSI));
    assert(TimeCardRegisterMapHasUARTPort(&facebookMSI, TIMECARD_UART_GNSS));
    assert(TimeCardRegisterMapHasUARTPort(&facebookMSI, TIMECARD_UART_GNSS2));
    assert(TimeCardRegisterMapHasUARTPort(&facebookMSI, TIMECARD_UART_MAC));
    assert(TimeCardRegisterMapHasUARTPort(&facebookMSI, TIMECARD_UART_NMEA));
    assert(facebookMSI.requiredBarSize >=
           facebookMSI.i2cOffset + kTimeCardI2CRegisterLength);
    assert(facebookMSI.requiredBarSize <
           facebookMSI.todOffset + kTimeCardTodUtcStatus + 4u);
    AssertExactBarBoundary(facebookMSI);
    AssertDriverAccessesFit(facebookMSI);

    const TimeCardRegisterMap facebookMSIX =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 2, 64);
    assert(facebookMSIX.layout == kTimeCardLayoutLitePCIe);
    assert(facebookMSIX.clockOffset == 0x03000000u);
    assert(facebookMSIX.todOffset == 0x03050000u);
    assert(facebookMSIX.uartOffsets[3] == 0x02191000u);
    assert((facebookMSIX.capabilities & kTimeCardCapabilityUART) != 0);
    AssertExactBarBoundary(facebookMSIX);
    AssertDriverAccessesFit(facebookMSIX);

    const TimeCardRegisterMap futureFacebook =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 3, 64);
    assert(futureFacebook.layout == kTimeCardLayoutUnknown);

    const TimeCardRegisterMap unreadableFacebook =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, UINT8_MAX, 0);
    assert(unreadableFacebook.layout == kTimeCardLayoutUnknown);
    assert(!TimeCardRegisterMapFits(UINT64_MAX, &unreadableFacebook));

    const TimeCardRegisterMap shiftedWithoutMSIX =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 2, 0);
    const TimeCardRegisterMap classicWithMSIX =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 0, 64);
    const TimeCardRegisterMap unreadableMSIX =
        TimeCardRegisterMapForDevice(0x1d9b, 0x0400, 2, UINT32_MAX);
    assert(shiftedWithoutMSIX.layout == kTimeCardLayoutUnknown);
    assert(classicWithMSIX.layout == kTimeCardLayoutUnknown);
    assert(unreadableMSIX.layout == kTimeCardLayoutUnknown);

    const TimeCardRegisterMap celesticaMSI =
        TimeCardRegisterMapForDevice(0x18d4, 0x1008, 1, 0);
    const TimeCardRegisterMap celesticaMSIX =
        TimeCardRegisterMapForDevice(0x18d4, 0x1008, 2, 64);
    assert(celesticaMSI.boardProfile == kTimeCardBoardCelestica);
    assert(celesticaMSI.layout == kTimeCardLayoutClassic);
    assert(celesticaMSIX.layout == kTimeCardLayoutLitePCIe);
    AssertExactBarBoundary(celesticaMSI);
    AssertExactBarBoundary(celesticaMSIX);
    AssertDriverAccessesFit(celesticaMSI);
    AssertDriverAccessesFit(celesticaMSIX);

    const TimeCardRegisterMap art =
        TimeCardRegisterMapForDevice(0x1ad7, 0xa000, 2, 16);
    assert(art.boardProfile == kTimeCardBoardOroliaART);
    assert(art.layout == kTimeCardLayoutART);
    assert(art.clockOffset == 0x01000000u);
    assert(art.todOffset == 0);
    assert(!TimeCardRegisterMapHasTOD(&art));
    assert(!TimeCardRegisterMapHasLED(&art));
    assert(!TimeCardRegisterMapHasI2C(&art));
    assert((art.capabilities & kTimeCardCapabilityReadClock) != 0);
    assert((art.capabilities & kTimeCardCapabilityTOD) == 0);
    assert((art.capabilities & kTimeCardCapabilityLED) == 0);
    assert((art.capabilities & kTimeCardCapabilityI2C) == 0);
    assert((art.capabilities & kTimeCardCapabilitySensors) == 0);
    assert((art.capabilities & kTimeCardCapabilityUART) != 0);
    assert(art.uartOffsets[0] == 0x00161000u);
    assert(art.uartOffsets[1] == 0);
    assert(art.uartOffsets[2] == 0x00190000u);
    assert(TimeCardRegisterMapHasUARTPort(&art, TIMECARD_UART_GNSS));
    assert(!TimeCardRegisterMapHasUARTPort(&art, TIMECARD_UART_GNSS2));
    assert(TimeCardRegisterMapHasUARTPort(&art, TIMECARD_UART_MAC));
    assert(!TimeCardRegisterMapHasUARTPort(&art, TIMECARD_UART_NMEA));
    AssertExactBarBoundary(art);
    AssertDriverAccessesFit(art);

    const TimeCardRegisterMap adva =
        TimeCardRegisterMapForDevice(0xad5a, 0x0400, 7, 32);
    const TimeCardRegisterMap advaX1 =
        TimeCardRegisterMapForDevice(0xad5a, 0x0410, 7, 64);
    assert(adva.boardProfile == kTimeCardBoardADVA);
    assert(advaX1.boardProfile == kTimeCardBoardADVAX1);
    assert(adva.layout == kTimeCardLayoutClassic);
    assert(advaX1.layout == kTimeCardLayoutClassic);
    assert(adva.clockOffset == 0x01000000u);
    assert(adva.todOffset == 0x01050000u);
    assert(TimeCardRegisterMapHasTOD(&adva));
    assert(TimeCardRegisterMapHasLED(&adva));
    assert((adva.capabilities & kTimeCardCapabilityLED) != 0);
    assert(TimeCardRegisterMapHasI2C(&adva));
    assert((adva.capabilities & kTimeCardCapabilityI2C) != 0);
    assert((adva.capabilities & kTimeCardCapabilitySensors) != 0);
    assert((adva.capabilities & kTimeCardCapabilityUART) != 0);
    assert(adva.uartOffsets[1] == 0);
    assert(adva.uartOffsets[2] == 0x00181000u);
    assert(TimeCardRegisterMapHasUARTPort(&adva, TIMECARD_UART_GNSS));
    assert(!TimeCardRegisterMapHasUARTPort(&adva, TIMECARD_UART_GNSS2));
    assert(TimeCardRegisterMapHasUARTPort(&adva, TIMECARD_UART_MAC));
    assert(!TimeCardRegisterMapHasUARTPort(&adva, TIMECARD_UART_NMEA));
    AssertExactBarBoundary(adva);
    AssertExactBarBoundary(advaX1);
    AssertDriverAccessesFit(adva);
    AssertDriverAccessesFit(advaX1);

    const TimeCardRegisterMap unknown =
        TimeCardRegisterMapForDevice(0x1234, 0x5678, 0, 0);
    assert(unknown.boardProfile == kTimeCardBoardUnknown);
    assert(unknown.layout == kTimeCardLayoutUnknown);
    assert(unknown.capabilities == 0);
    assert(!TimeCardRegisterMapFits(UINT64_MAX, &unknown));

    assert(std::strcmp(TimeCardBoardProfileName(kTimeCardBoardOroliaART),
                       "Orolia/Safran ART") == 0);
    assert(std::strcmp(
               TimeCardRegisterLayoutName(kTimeCardLayoutLitePCIe),
               "shifted LitePCIe map") == 0);
    return 0;
}
