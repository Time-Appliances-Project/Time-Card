#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# Local disposable VM only. Never run against the hardware/HLK host.
set -euo pipefail
here=$(cd -- "$(dirname -- "$0")" && pwd)
work=$(dirname -- "$here")
src="$work/linux"
mkdir -p "$work/build" "$work/evidence"
case ${1:?objects|kunit} in
objects)
    for arch in x86_64 i386; do
        for config in allmodconfig allyesconfig; do
            out="$work/build/$arch-$config"
            make -s -C "$src" O="$out" ARCH="$arch" CROSS_COMPILE=x86_64-linux-gnu- "$config"
            make -C "$src" O="$out" ARCH="$arch" CROSS_COMPILE=x86_64-linux-gnu- \
                -j8 W=1 KCFLAGS=-Werror drivers/ptp/ drivers/net/dsa/sja1105/sja1105_ptp.o
            sha256sum "$out/.config"
            echo "PASS: $arch $config W=1 KCFLAGS=-Werror PTP and SJA1105 PTP"
        done
    done
    sha256sum "$src/drivers/ptp/ptp_chardev.c" "$src/drivers/ptp/ptp_clock.c" "$src/drivers/ptp/ptp_ocp.c" "$src/drivers/ptp/ptp_sysfs.c" "$src/drivers/net/dsa/sja1105/sja1105_ptp.c"
    ;;
kunit)
    # This review-only fixture is not included in the submitted series.
    if ! grep -q ptp_cleanup_review_test "$src/drivers/ptp/Makefile"; then
        patch -d "$src" -p1 --forward < "$work/tests/kunit-integration.patch"
    fi
    cp "$work/tests/ptp_cleanup_review_test.c" "$src/drivers/ptp/ptp_cleanup_review_test.c"
    python3 "$src/tools/testing/kunit/kunit.py" run --arch=x86_64 --jobs=8 \
        --cross_compile=x86_64-linux-gnu- --build_dir="$work/build/kunit" \
        --kunitconfig="$work/tests/cleanup.kunitconfig" --timeout=180 \
        --qemu_args='-nic none' 'ptp-cleanup-review*'
    cp "$work/build/kunit/test.log" "$work/evidence/ptp-cleanup.console.log"
    cp "$work/build/kunit/.config" "$work/evidence/kunit.config"
    ;;
*) exit 2 ;;
esac
