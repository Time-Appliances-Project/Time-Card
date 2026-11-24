PTP common-driver v5 regression harnesses
========================================

Reproducers and test fixtures supporting the eight-patch net v5 series:
https://lore.kernel.org/r/20261123-timecard-common-v5-d669cfa034-0-ahmadexp@gmail.com

These are out-of-tree review fixtures, not proposed in-tree selftests or
production drivers. Nothing here installs a kernel, loads a module, opens
a hardware device, changes firmware, or reboots the host. Kernel builds
and KUnit runs belong in a disposable Linux build environment.

Exact source
------------
Public net base: 4392bb809812ac79449cd0cf1f5e00469ee102d1
Expected v5 tree: 6d0446d9812f3fa4207160d5a63086938cb757f8
mail/ contains unchanged copies of the submitted cover and eight signed
patches. Their sign-offs belong to that already-certified series; no new
certification or review tag is asserted for these test fixtures.

Requirements
------------
Models: Python 3, Git, and a C compiler with pthread, AddressSanitizer and
UndefinedBehaviorSanitizer support. Tested with Apple Clang on macOS and
GCC 13.3.0 on aarch64 Ubuntu 24.04.
Kernel builds: Linux, GNU make, Bash, Python 3, x86_64-linux-gnu GCC and
binutils (including 32-bit kernel support), flex, bison, bc, OpenSSL and
libelf development headers, dwarves/pahole, and QEMU system x86_64.
Reserve approximately 20 GB of scratch space. No root access is needed
after dependencies have been installed.

Reproduce
---------
To obtain only this directory from the publication branch:

    git clone --filter=blob:none --sparse --branch ptp-common-v5-tests-20261124 https://github.com/Time-Appliances-Project/Time-Card.git timecard-ptp-tests
    git -C timecard-ptp-tests sparse-checkout set DRV/Linux/tests/common-v5
    cd timecard-ptp-tests/DRV/Linux/tests/common-v5

From this directory, use a NEW destination for the disposable kernel:

    bash prepare-kernel.sh /absolute/path/to/test-work/linux

This fetches only the pinned net base, applies the eight supplied patches
with git am, and checks the complete resulting Git tree. It refuses an
existing destination. To avoid downloading a base you already have, pass
a local Git repository containing that commit as the second argument:

    bash prepare-kernel.sh /absolute/path/to/test-work/linux /path/to/net

Then run the userspace models (100 repetitions of each concurrency suite):

    bash run-models.sh /absolute/path/to/test-work/linux

The runners create private temporary directories and extract functions
from that exact source. They do not modify the source tree. Expected
failures of deliberately broken variants are captured by the mutation
runners; those runners fail unless a runtime assertion detects the bug.
Some compiler/core-dump notices for intentional assertion failures are
normal. REPEAT=1 can be used for a quick smoke run, not the reported
100-run result.

For Linux build and QEMU tests, stage the immutable tests beside linux/:

    cp -R tests /absolute/path/to/test-work/tests
    mkdir -p /absolute/path/to/test-work/evidence
    bash /absolute/path/to/test-work/tests/build-review.sh objects
    bash /absolute/path/to/test-work/tests/build-review.sh kunit

Run models and object builds BEFORE the KUnit step. KUnit deliberately
adds one Makefile entry and ptp_cleanup_review_test.c to the disposable
kernel. This is the complete missing PTP KUnit integration; upstream
drivers/ptp/ does not need to supply any pre-existing test infrastructure.
The fixture uses a synthetic clock and the real registration/unregistration
and sysfs store callbacks. QEMU has no network device or PCI passthrough.

Test mapping and results
------------------------
v5 1: run-runtime-tests.py fixed, runtime.c and three KUnit store tests.
      Four controlled interleavings per run; all three sysfs callbacks
      serialized with ioctl paths; permissions, errors and interruptions.
v5 2: run-runtime-tests.py sja and sja-runtime.c. Fourteen modeled
      chip/direction combinations, repeated disable, enable and errors.
v5 3: run-cleanup-tests.py, cleanup_test.c and five KUnit teardown tests.
      Late/in-flight enables, six channels, zero/unassigned pins, absent
      channels, IRQ drain, shared PPS subscriptions, empty-map prearming.
v5 4: run-routing-tests.py with no mode argument, or with multi,
      x1-direction, or x1-disabled.
      Hardware selectors, 4,669 input masks, DPLL get-before-set, X1
      direction-to-input zero selector and subsequent PPS recovery.
v5 5: run-routing-tests.py rebind and run-boundary-tests.py.
      243 FB/ADVA/X1 retained-mux states, all four connectors, no MMIO
      writes, legacy fixed directions. Patch 5 also tested alone on net.
v5 6: disabled-input reporting and subsequent frequency re-enable.
      Boundary tests show X1 recovery already works after patch 4.
v5 7: DCF77 at 77,500 Hz in the normal routing suite.
v5 8: actual ART accessors report 10 MHz in the art routing suite.

results/original/ contains the November 23 validation logs: four x86_64/
i386 allmodconfig/allyesconfig PTP subtree and SJA1105 object builds with
W=1 KCFLAGS=-Werror; eight QEMU KUnit passes with KASAN and lockdep;
100 cleanup, 100 runtime and 100 SJA1105 suites; routing/boundary tests;
20 assertion-detected negative variants. These are targeted builds, not
claims of four complete allmodconfig/allyesconfig kernel builds.
Local directory names in these logs are normalized to <TEST_ROOT> and
<TEMP_ROOT>. Result lines, diagnostics and hashes are otherwise preserved.

results/publication/ records fresh 100-run model suites on macOS and
aarch64 Linux, all 20 negative variants on each host, a network fetch of
the pinned net base followed by exact v5 tree verification, and all eight
QEMU KUnit passes from that fresh checkout with KASAN and lockdep.
The harness logic and original KUnit integration are unchanged from the
review package. Publication adds documentation, source preparation and
verification wrappers, creation of missing build/output directories,
license notices, and a checksum manifest.

Limitations
-----------
No physical OCP/Time Card or SJA1105 switch was tested for these fixes.
No physical unbind/rebind, retained-mux experiment, PCIe interrupt timing
or SPI transfer validation was performed. MMIO, IRQ, timer and permission
operations in the userspace models are stubbed. Their ordering assertions
are not proofs of physical timing or all possible interleavings.
KUnit tests call real store callbacks directly, not through mounted
sysfs/kernfs, and use a test clock, not the OCP hardware driver.

The reproduction tests cover explicit injected schedules and initial
states, including a modeled prearmed empty-map source. That state was
not observed on a physical card. This package provides reproducible
software evidence, not a replacement for hardware testing.

Integrity, license and provenance
---------------------------------
    python3 verify-package.py

SHA256SUMS covers this public package, excluding the manifest itself.
The scripts and fixtures are GPL-2.0-only; see LICENSE. Extracted kernel
functions remain covered by their original kernel licenses. Submitted
patch text and its existing provenance disclosures are preserved in mail/.
The kernel-required tool-origin and discovery descriptions for the fixes
and tests are in that cover letter and the individual patch messages.
No private correspondence, credentials, local signing records or transport
receipts are included.
