/* SPDX-License-Identifier: BSD-3-Clause */
#ifndef TIMECARD_PTM_H
#define TIMECARD_PTM_H
#include "TimeCardTiming.h"

// Read the OS-configured requester. No PCI configuration writes.
template <typename IO>
bool TimeCardPTMEnabled(IO &io) {
    uint32_t off = 0x100;
    for (unsigned i = 0; i < 256 && off >= 0x100 && off <= 0xffc && !(off & 3); ++i) {
        const uint32_t h = io.config(off);
        if (!h || h == UINT32_MAX) break;
        if ((h & 0xffff) == 0x1f && off <= 0xff4) {
            const uint32_t caps = io.config(off + 4), control = io.config(off + 8);
            return caps != UINT32_MAX && control != UINT32_MAX && (caps & control & 1);
        }
        off = h >> 20;
    }
    return false;
}

// Serialized by the caller. Both exchanges must belong to this request.
// The responder interval in exchange two belongs to exchange one.
template <typename IO>
TimeCardTimingResult TimeCardReadAdvaPTM(IO &io, const TimeCardRegisterMap &map,
                                        uint64_t barSize, TimeCardPTMSample &out) {
    using R = TimeCardTimingResult;
    constexpr uint64_t base = 0x30000;
    out = {};
    if (!TimeCardAdvaTiming(map.boardProfile) || !TimeCardRegisterMapFits(barSize, &map) ||
        !TimeCardRangeFits(barSize, base, 44) || !TimeCardPTMEnabled(io)) return R::unsupported;
    uint32_t saved = 0, status = 0;
    if (!io.read(base, &saved) || !io.read(base + 4, &status)) return R::readFailed;
    if ((saved & ~1u) || (status & ~1u)) return R::stale;
    auto waitFor = [&](uint32_t target) {
        for (unsigned attempt = 0; attempt < 100; ++attempt) {
            if (!io.read(base + 4, &status) || status == UINT32_MAX) return false;
            if ((status & 3) == target) return true;
            io.delay();
        }
        return false;
    };
    auto stamp = [&](unsigned word, uint64_t &value) {
        uint32_t hi, lo;
        if (!io.read(base + word * 4, &hi) || !io.read(base + word * 4 + 4, &lo)) return false;
        value = (uint64_t(hi) << 32) | lo;
        return value != UINT64_MAX && value != 0;
    };
    auto sample = [&]() -> R {
        io.write(base, 0);
        if (!waitFor(0)) return R::stale;
        uint64_t start, end, card, master, last;
        uint32_t turnaround;
        io.write(base, 3);
        if (!waitFor(1) || !stamp(7, start) || !stamp(9, end)) return R::readFailed;
        io.write(base, 3);
        if (!waitFor(1) || !stamp(7, card) || !stamp(9, last) || !stamp(4, master) ||
            !io.read(base + 24, &turnaround) || !io.read(base + 4, &status) || status != 1)
            return R::readFailed;
        if (end <= start || end - start > 100000 || turnaround > end - start ||
            card <= end || last <= card || last - card > 100000) return R::stale;
        const uint64_t propagation = (end - start - turnaround) / 2;
        if (master <= propagation) return R::stale;
        out = {card, master - propagation, end - start, turnaround};
        return R::success;
    };
    const auto result = sample();
    io.write(base, saved);
    return result;
}
#endif
