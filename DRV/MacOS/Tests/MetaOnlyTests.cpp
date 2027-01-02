// SPDX-License-Identifier: BSD-3-Clause
#include <cassert>
#include <cstdint>
#include <cstring>
#include "TimeCardRegisters.h"
#ifndef TIMECARD_META_ONLY
#error Compile with TIMECARD_META_ONLY
#endif
int main() {
    assert(TimeCardBoardProfileForDevice(0x1d9b, 0x0400) == kTimeCardBoardFacebook);
    for (unsigned device = 0; device < 65536; ++device) {
        if (device != 0x0400)
            assert(TimeCardBoardProfileForDevice(0x1d9b, device) == kTimeCardBoardUnknown);
    }
    for (unsigned vendor = 0; vendor < 65536; ++vendor) {
        if (vendor != 0x1d9b)
            assert(TimeCardBoardProfileForDevice(vendor, 0x0400) == kTimeCardBoardUnknown);
    }
    const uint32_t excluded[] = {0x100818d4,0xa0001ad7,0x0400ad5a,0x0410ad5a,0x0420ad5a,0x10082163};
    for (uint32_t pci : excluded)
        assert(TimeCardBoardProfileForDevice(pci & 0xffff, pci >> 16) == kTimeCardBoardUnknown);
}
