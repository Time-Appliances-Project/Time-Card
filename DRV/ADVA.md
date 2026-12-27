# ADVA X1 and X2 in Time Card Studio

This development branch adds monitoring for two PCIe cards. An X1 revision 00 has passed Windows PHC and PTM readback with a test-signed
driver. X2 hardware validation and external PPS testing are pending. PCI identification works independently of clock access.

| Card | PCI vendor and device | Monitoring scope |
| --- | --- | --- |
| ADVA X1 | `ad5a:0410` | Hardware clock (PHC), PCIe PTM, PPS input and output status on supported native cores. Linux also reports available SMA and frequency readbacks. |
| ADVA X2 | `ad5a:0420` | PHC, PCIe PTM and PPS input status. Linux reports the internal traffic interface and error counters if the Ethernet driver is loaded. |

The older ADVA `ad5a:0400` has a separate layout. X2 has no X1 SMA routing,
frequency counter or PPS output core in this profile. X2 traffic statistics
alone cannot establish packet timestamping support.

## Identify the board before installing a driver

Windows PowerShell can list the present PCI functions even if Device Manager
shows an unknown device.

```powershell
Get-PnpDevice -PresentOnly |
  Where-Object InstanceId -Match '^PCI\\VEN_AD5A&DEV_(0410|0420)&' |
  Format-List Status,FriendlyName,InstanceId
```

On Linux, inspect the PCI function, the bound driver and the installed
module's supported IDs.

```sh
lspci -nnk -d ad5a:
modinfo -F alias ptp_ocp | grep -i ad5a
ls -l /sys/class/timecard/
```

On macOS, inspect PCI under System Information or run
`system_profiler SPPCIDataType`. Check the vendor and device together.

## Choose a connection

- **Windows local**. The new Studio build can identify a present X1 or X2
  through Plug and Play. Signed driver 1.52 does not match either card.
  Clock access requires the new 1.53 driver candidate and a compatible
  broker or authorized direct access. This source change does not replace
  the signed Hardware Setup payload. The driver permits measurement requests
  only for these two profiles.
- **macOS local**. Existing DriverKit source matches X1. This branch adds X2
  to the PCI match list and entitlement requests. Live use requires a
  properly signed and approved extension with the matching PCI permissions.
  X2 is limited to monitoring. X1 keeps its previous controls. The new PPS
  queries provide status only.
- **Linux remote**. Use a kernel-compatible driver with a matching PCI ID,
  a Time Card class device and a readable PHC. Install the updated
  [Linux helper](Remote/timecard-remote-bridge) as described in
  [Remote Time Card](Remote/README.md). In the standalone Mac client use
  the Linux host option. On Windows select **Linux ADVA monitor (read-only snapshots)**
  for a new SSH connection per refresh. Use the absolute path of the updated
  helper. It reports unmatched PCI devices separately from selectable clocks.
  Existing SSH trust and access permissions are required. The Mac App Store
  build excludes SSH connections.

## First capture

1. Save the PCI ID, driver version, kernel or OS version, board revision
   and firmware version if available. Select the intended card by identity.
2. Take two snapshots a few seconds apart. Confirm the same board and an
   advancing PHC. Record synchronization and clock source separately.
3. Check PCIe PTM. Native drivers request a card and PCIe root time pair
   only when PTM is enabled. Root time is not UTC. Linux x86-64 requests
   `PTP_SYS_OFFSET_PRECISE` from the PHC driver. A successful precise pair
   alone does not prove the underlying mechanism. Check the driver and
   platform before attributing it to PTM. An unavailable pair leaves PHC
   monitoring active. Record the error and do not treat it as zero offset.
4. Inspect PPS status. Linux reads the last recorded PPS assert and sequence
   without enabling events. A single historical timestamp does not establish
   a live signal. Check whether the sequence advances. Native monitoring
   skips unknown PPS core versions. On ADVA core 0.1.0, the input
   exposes a measured width and the generator uses a fixed width. The
   generation flag can persist after a fault clears. Record the raw input
   status before interpreting it. Confirm the meaning and clear behavior
   of bit 1 with the FPGA image provider. Internal PHC capture does not
   verify the external SMA pin.
5. On Windows, X1 with an enabled UBX ToD core 0.2.3 reports receiver
   validity separately from PHC synchronization. **No fix data** means
   the fix field is invalid. An invalid satellite field cannot establish
   how many satellites are visible. Check UTC validity and the selected
   PPS source before treating the clock as GNSS-disciplined.
6. On X2, compare the displayed network interface with its PCI ancestry
   before checking `ethtool -T <interface>`. Save the snapshots and any
   driver errors. Leave clock steering, PPS configuration, firmware and
   network settings unchanged during this check.

The Linux helper does not install a kernel module, enable PTM, update the
CPLD or start a servo. The measurement display does not qualify the PHC
epoch or interpret SSH latency as clock accuracy.
