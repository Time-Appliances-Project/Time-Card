// SPDX-License-Identifier: BSD-3-Clause
#include <cassert>
#include <cstdint>
#include <cstddef>
#include <initializer_list>
#include "TimeCardPTM.h"
#include "TimeCardPPS.h"

struct Fixture {
    unsigned state = 0, dialog = 0, writes = 0, waits = 0;
    bool path = true, timeout = false, stale = false;
    uint32_t turnaround = 80, ppsVersion = 0x01040000;
    uint32_t config(uint32_t addr) {
        if (addr == 0x100) return 0x12000001;
        if (addr == 0x120) return 0x1f;
        return (addr == 0x124 || (path && addr == 0x128)) ? 1 : 0;
    }
    void delay() { ++waits; }
    void write(uint64_t addr, uint32_t value) {
        assert(addr == 0x30000);
        ++writes;
        state = value == 3 ? (timeout ? 2 : 1) : 0;
        if (value == 3) ++dialog;
    }
    bool read(uint64_t addr, uint32_t *out) {
        if (addr >= 0x01030000) {
            *out = (addr & 0xff) == 12 ? ppsVersion : 1;
            return true;
        }
        const unsigned word = (addr - 0x30000) / 4;
        switch (word) {
            case 0: *out = 0; break;
            case 1: *out = state; break;
            case 4: case 7: case 9: *out = 2; break;
            case 5: *out = 4000; break;
            case 6: *out = turnaround; break;
            case 8: *out = stale ? 1000 : 1000 * dialog; break;
            case 10: *out = 1000 * dialog + 600; break;
            default: return false;
        }
        return true;
    }
};

int main() {
    using R = TimeCardTimingResult;
    constexpr uint64_t size = 0x02000000;
    for (uint16_t id : {0x0410, 0x0420}) {
        auto map = TimeCardRegisterMapForDevice(0xad5a, id, 3, 64);
        const bool x2 = id == 0x0420;
        assert(map.boardProfile == (x2 ? kTimeCardBoardADVAX2 : kTimeCardBoardADVAX1));
        assert(map.clockOffset == 0x01000000 && TimeCardRegisterMapFits(size, &map));
        assert(!TimeCardRegisterMapFits(map.requiredBarSize - 1, &map));
        if (x2) {
            assert(!map.smaMap1Offset && !map.todOffset && !map.i2cOffset);
            assert(!TimeCardClockSourceMask(&map, 0x01050000));
        }
        assert(TimeCardPPSOffset(&map, size, 1) == (x2 ? 0u : 0x01030000u));
        assert(TimeCardPPSOffset(&map, size, 2) == 0x01040000);
        Fixture io;
        TimeCardPPSState pps{};
        assert(TimeCardQueryPPS(io, map, size, 2, pps) == R::success && pps.validFields && !pps.writableFields);
        io.ppsVersion = 0x00010000;
        assert(TimeCardQueryPPS(io, map, size, 2, pps) == R::success && pps.validFields == 31 && !pps.writableFields);
        if (!x2)
            assert(TimeCardQueryPPS(io, map, size, 1, pps) == R::success && pps.validFields == 23 && !pps.writableFields);
        TimeCardPTMSample pair{};
        io.path = false;
        assert(TimeCardReadAdvaPTM(io, map, size, pair) == R::unsupported && !io.writes);
        io.path = true;
        assert(TimeCardReadAdvaPTM(io, map, 4096, pair) == R::unsupported && !io.writes);
        assert(TimeCardReadAdvaPTM(io, map, size, pair) == R::success && io.writes == 4);
        assert(pair.rootNS == (2ull << 32) + 3740 && pair.roundTripNS == 600 && pair.responderNS == 80);
        io.timeout = true;
        assert(TimeCardReadAdvaPTM(io, map, size, pair) == R::readFailed);
        assert(!pair.cardNS && io.waits == 100 && !io.state);
        io.timeout = false;
        io.turnaround = 601;
        assert(TimeCardReadAdvaPTM(io, map, size, pair) == R::stale && !pair.rootNS);
        io.turnaround = 0;
        io.stale = true;
        assert(TimeCardReadAdvaPTM(io, map, size, pair) == R::stale && !pair.rootNS);
    }
    auto original = TimeCardRegisterMapForDevice(0xad5a, 0x0400, 0, 0);
    TimeCardPTMSample pair{};
    Fixture io;
    assert(TimeCardReadAdvaPTM(io, original, size, pair) == R::unsupported && !io.writes);
}
