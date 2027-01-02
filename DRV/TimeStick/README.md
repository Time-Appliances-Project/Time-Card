# Time Stick in Time Card Studio

Choose **Time Stick** in Studio. This is a local USB instrument, independent of
the paired Time Card host, and does not use a Mac gateway. Attach a supported
Time Stick with a data-capable cable or powered adapter. Use a prepared stick
on iPhone and iPad. Initial provisioning of a new device needs a supported
desktop and can write flash. Verify identity, disconnect other readers and
review the confirmation before installing or changing firmware.

## Using the workspace

- **Device**: connect, identify the device and check its reported capabilities.
  Configure the supported timing role (grandmaster, follower or automatic),
  domain, exchange rate and servo. PTP packets use the Ethernet link. USB MIDI
  or compatible USB Ethernet carries control and telemetry. Check both ends of
  the link for matching profiles and domains. Stop and verify idle before
  unplugging. Switching firmware or boot modes can re-enumerate USB.
- **Dashboard**: follow timestamp exchanges, offset, path delay, frequency,
  clock lock, grandmaster activity and diagnostic messages. The controls
  available depend on the negotiated firmware and host.
- **Runs**: reopen measured sessions and export reports or PPS captures.
  Measured sessions are saved locally and can contain device and GNSS data.
  Review files before sharing.
- **Precision clock and pulses**, **PPS settings** and **GNSS serial**:
  bridge the in-app clock, test supported outputs, capture or generate pulses,
  and inspect receiver data. Host USB precision timing requires compatible
  hardware and driver support. Mobile light and vibration depend on the device.
- **Firmware**: inspect status, use signed RAM packages and check compatible
  persistent updates. Firmware requests can send compatibility fields to
  api.ispcs.app. Installed firmware, hardware revision and recovery support
  determine the operations shown. Do not interrupt a pending installation.
- **Simulation** on iPhone and iPad: practice without hardware or an account.
  The iOS workspace has no leaderboard, device requests or sign-in.
- **Contest and more** on desktop: run a simulation or the local servo challenge without
  an account. Sign in only to use the ISPCS leaderboard or request a device.
  The session is in memory. Sharing an entry or contact and delivery details
  requires explicit consent. No submission is needed for local timing.
- **TimeNIC** on Windows and Linux: separate USB-independent timing over a
  supported host adapter. Check the selected adapter and permissions before
  starting. Do not run competing clock controllers.

## Build

Keep the entire `DRV/TimeStick` directory in the checkout. Use Node.js 22.12+
or 24+, with npm. Run the following **inside this directory**:

```sh
npm ci --ignore-scripts
npm run build
npm test
```

`apps/mobile` contains the shared Time Stick screens and protocol fixtures.
`apps/studio` supplies navigation, adapters, local storage and UI components.
The interface is bundled locally; no development server or remote scripts are
required. The embedded updater compatibility version is distinct from Studio's
marketing version. Keep its version, native allowlist and signed assets in sync.
See [component notices](NOTICE.md) for distribution terms.

### Apple

Build the usual iOS and macOS Xcode schemes after installing dependencies.
Their build phases run the bundler and stage the interface, firmware and
notices in the app. Native MIDI, UDP, timing, recovery, file sharing, optional
ISPCS requests and lifecycle handling live in `Apple`. Leaving the tab or
backgrounding the mobile app requests shutdown. The simulator is suitable
for UI and simulation, not for physical USB validation.

### Windows

Build x64 Studio in a Visual Studio Developer PowerShell with MSBuild,
.NET Framework 4.7.2 targeting pack, MSVC, WebView2, Rust MSVC, Node, Python,
PyInstaller and cryptography available. The project invokes `build-windows.ps1`
and stages the workspace, Ethernet peer, factory utility and notices under
`TimeStick` beside the WPF executable. The regular ZIP and MSIX stage these
files. The historical signed two-executable offline archive is a separate
release process and does not include this workspace. Use `/p:SkipTimeStick=true`
only for a host-only development build. First-time setup may require usbipd-win
and exclusive local sharing of the selected device. No driver is installed by
the build.

### Linux

The Studio Snap builder stages the GTK launcher, Tauri workspace, factory
utility, firmware and optional clock services. For a standalone release build,
run `bash build-linux.sh ../Linux/TimeCardControlCenter/target/release` here
after building Studio. Install the normal Studio requirements plus Rust,
pkg-config, GTK3, WebKitGTK 4.1 and PulseAudio development headers, Python 3
with PyUSB and cryptography, and libusb. Keep the factory directory and
executables together. Both desktop platforms use `apps/windows/src-tauri`;
the Linux-specific transport is selected by Rust target configuration.

Check ALSA MIDI access and USB device permissions for the current user.
In a confined Snap, hardware-observe, alsa, raw-usb or audio-playback may
need to be connected. Optional USB clock and TimeNIC services start disabled.
USB clock precision needs the [host PTM module](apps/linux/ptm/README.md).
TimeNIC also requires LinuxPTP, an authorized user ID (`timenic.uid`) and
the appropriate PTP/network permissions. Enable these services only on an
approved timing host. No service or kernel module is needed for simulation.

## Verification

- `npm test` runs the TypeScript protocol, firmware, presentation and simulation
  fixtures. The optional C updater peer tests require `TIMESTICK_UPDATER_PEER`
  pointing at the in-memory test executable, never a physical device.
- Run `node build.mjs --ios` and `npm run build` to build both variants.
  `node tests/workspace.mjs` runs five UI profiles with mocked
  native replies and blocked external HTTPS. Install Chrome or set `CHROME_PATH`.
- `node tests/receiver.mjs` on macOS runs the Swift MIDI/role, GNSS, servo,
  signed RAM, shutdown and archive fixtures with isolated temporary app storage.
- Before release, check a signed build on each host: enumeration, matching
  device identity, two-stick role negotiation, actual GNSS/PPS, capture and
  export, disconnect and recovery, and optional sign-in using a test account.
  Validate firmware installation separately on designated test hardware.
  Review store privacy declarations and signing for the new components.
