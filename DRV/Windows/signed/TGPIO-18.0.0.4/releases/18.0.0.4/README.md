# TGPIO-TSync 18.0.0.4 for Windows x64

Author: Ahmad Byagowi

Microsoft-signed driver package, released December 9, 2026. Microsoft approved
Windows 11 Client family version 25H2, x64. The driver date is November 13, 2026.
The original signed files are preserved byte for byte in `Driver/`.

Use [the Windows installation instructions](../../README.md) and
`../../Install-SignedDriver.ps1` from the repository or release ZIP. The signed
INF defaults to W890 addresses. The installer configures the selected board
profile while the device is disabled, then starts it.

`Tools/tgpioctl.exe` is the matching user-mode control tool. The Microsoft
catalog covers the driver package, not the control tool or installer scripts.
`RELEASE.json` records provenance, checksums and the tested scope. The source
used for the signed binary is commit
`5150ae915d6418953e17281df39363004e026cd0`; the matching Windows source is
included in the repository.

W890 wired loopback passed before and after a warm restart with test signing
off. Z890 installation and read-only interface checks passed. Precision timing
requires a bare-metal boot without the Windows hypervisor. The Z890 loopback,
Z890 warm restart and external UTC accuracy are not claimed as qualified.

See `LICENSE.txt` for the existing TGPIO Non-Commercial License. Commercial
use requires Ahmad Byagowi's prior written permission.
