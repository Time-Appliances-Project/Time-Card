# Time Card Studio USB precision timing for Linux

This optional host driver is bundled as source in the Time Card Studio amd64 Snap.
The desktop and clock service remain strictly confined. The kernel extension
requires a one-time administrator installation on the Ubuntu host.

## Setup

On Ubuntu with DKMS and matching kernel headers available, run these in a
normal host terminal. Review the driver and installation script first.

    sudo apt install build-essential dkms mokutil linux-headers-$(uname -r)
    sudo snap connect time-card-studio:hardware-observe
    sudo snap connect time-card-studio:alsa
    sudo snap connect time-card-studio:raw-usb
    sudo bash /snap/time-card-studio/current/usr/lib/timecard-stick/ptm/install.sh

Use the host's normal DKMS signing policy. With Secure Boot enabled, the
signing certificate must be trusted by the running kernel. If it is new,
follow Ubuntu's Machine Owner Key enrollment procedure and rerun the last
command after reboot. Never disable validation or copy a signing key into
the Snap. The installer does not enroll certificates or modify boot settings.
DKMS rebuilds the installed source for kernel upgrades. Snap refreshes do
not install new kernel code. Review and install future driver updates separately.

## Support

Plug a Time Stick V3 directly into a PCI xHCI SuperSpeed port. Compatible
firmware must export the UPT1 snapshot. Both native Ethernet (0581 configuration
2) and MIDI timing (0500 configuration 1) are recognized. A successful link
measurement enables the read-only clock service for that attachment. Ethernet
clock readiness is independent. Use Timing in Time Card Studio for the existing PTP tools.

The driver never binds a USB interface or sets the system clock. For an
Intel 8086:7f6e revision 10 Gen 1 controller with a 64 KiB BAR0, it may
clear bit 11 at 0x8e64 after two matching reads of 0x0021d87c. That setting
is shared across the controller. The driver verifies 0x0021d07c and, if
it made the change, restores the original setting when the last matching
stick disconnects or the driver unloads. Other PCI xHCI controllers must
already support link delay measurement. Only the standard runtime clock
is read after calibration succeeds on those controllers. USB 2, hubs,
unsupported firmware and failed calibration do not expose PTM.

## Check or remove

    dkms status -m timestick-ptm
    sudo journalctl -k -b --grep='Time Stick PTM'
    sudo snap run time-card-studio.ptm-status

The status command lists attached sticks with a fresh host microframe when
available. The firmware still has to supply a valid matching device sample.
The clock service does not claim absolute UTC accuracy.

To uninstall the driver, close Time Card Studio, remove its autoload rule, unload
the driver and remove the DKMS package.

    sudo rm /etc/udev/rules.d/86-ispcs-ptm.rules
    sudo udevadm control --reload
    sudo modprobe -r timestick_ptm_host
    sudo dkms remove timestick-ptm/2.0.0 --all

The system administrator can archive or remove /usr/src/timestick-ptm-2.0.0.
Removing the Snap alone does not uninstall a host DKMS package.
