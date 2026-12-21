# Timing workspace in Time Card Studio

The desktop preview hosts the eight timing tools inside the main window. SwiftUI and WPF own navigation, connection settings, session lifetime, live status and job controls. WKWebView and WebView2 render the shared graph editor, instrument panels and plots. The same bundled runtime runs on each platform. No terminal, external browser or separate Python installation is needed to use the preview.

[Measurements](../MEASUREMENTS.md) covers live and recorded phase, packet timing, signal inputs, wander, limits and PDF export.

## Choose a desktop build

- [Time Card Studio for macOS](../../../DRV/MacOS/README.md#choose-a-connection)
  can host the tools in the same app as local DriverKit and remote card access.
  The standalone staging script below produces a separate evaluation bundle.
- [Time Card Studio for Windows](../../../DRV/Windows/TimeCardControlCenter/README.md#studio-157-development-build)
  loads the tools when built with the timing runtime.
- Use [Remote Time Card](../../../DRV/Remote/README.md) for a card’s sensors
  and GNSS. Use **Timing host** here for Linux PHCs and PTP jobs.

## First run

Start offline in **Timing workspace**. Choose **Designer** and press **Run** to see a synthetic clock, filtered phase, frequency and jitter. Choose **Servo lab** to compare controllers. Save the design and export traces in **Logbook** before switching hosts. The draft is local and does not restore hardware jobs.

For a Linux timing host, configure key-based OpenSSH login and verify the host key for the same OS account that runs Studio. The host needs Python 3, permission to read the selected PHCs and LinuxPTP on the host PATH for native PTP daemon roles. Use **Timing host**, enter an alias or `user@host`, then connect read only. Enable noninteractive sudo only for a trusted installation and host that require elevated PHC access. The elevated worker executes the bundled clock and analysis code on the host. No SSH password or private key is packaged.

Check clock inventory in **Clocks & ports**. Plan comparisons and review them before starting. Stop host jobs and finish recording before disconnecting. Navigating between tools preserves the session. Switching hosts clears traces. Native Time Card samples are raw card minus system time, with no UTC or TAI correction. A stopped card feed becomes inactive after ten seconds. See the [experiment guide](../README.md) for control risks, recordings and device limits.

## Session boundary

Studio starts the helper with `--native` and either `--offline` or `--ssh` with `--observe`. It binds two loopback ports for the tools and PTPBox, sends a one-use bootstrap URL over the child output pipe, and requires a session cookie. Closing the input pipe ends the helper. SSH uses batch mode with strict host checking. Control is opt-in per connection. The app uses a read-only PTPBox observer. External appliance administration and Time Stick flashing remain separate operations.

## Building a private preview

Prepare the optional licensed components using [the build instructions](../README.md#build-and-verification) first. Do not commit the vendor directory. Run tests from `Software/TimingStudio`.

### macOS 14 and later

Use the project in `DRV/MacOS`. Build the TimeCardMacOS scheme in Release without APP_STORE. With universal Python 3.11 and PyInstaller 6.22.3 active, run the following from `Software/TimingStudio`. Use a new staging directory.

```sh
out=$(mktemp -d)
native/build-engine.sh "$out"
native/stage-mac.sh "$PRODUCTS/Time Card Studio.app" "$out/TimingEngine" "$out/Time Card Studio.app"
ditto -c -k --keepParent --norsrc "$out/Time Card Studio.app" "$out/TimeCardStudio-macOS.zip"
```

Set `PRODUCTS` to the compiled products directory. The local ad hoc signature, separate bundle identifier and omitted DriverKit extension are for evaluation. Driver activation and removal are disabled for this identifier. The Store target excludes this integration.

### Windows x64

Build the normal Release native discipline library first. Use .NET Framework 4.7.2 build tools, the Microsoft.Web.WebView2 1.0.3650.58 NuGet archive and the Python 3.13.12 x64 embeddable archive. The host needs the WebView2 Runtime. Supply paths to both archives in PowerShell, then run from `Software/TimingStudio`.

```powershell
$wheels = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
python -m pip download --only-binary=:all: --platform win_amd64 --implementation cp --python-version 313 --abi cp313 --require-hashes -r native/windows-ssh.txt -d $wheels
$stage = Join-Path $env:TEMP ([guid]::NewGuid().ToString())
.\native\Stage-Timing.ps1 -Stage $stage -WebViewPackage $webview -PythonPackage $python -WheelDirectory $wheels
msbuild ..\..\DRV\Windows\TimeCardControlCenter\TimeCardControlCenter.csproj /t:Rebuild /p:Configuration=Release "/p:TimingRuntime=$stage"
```

Keep the Timing directory, WebView2 loader and assemblies, licenses and notices beside the executable. For the portable build rename TimeCardControlCenter.exe and its .exe.config together to TimeCardStudio.exe and TimeCardStudio.exe.config. The ordinary project omits the workspace when TimingRuntime is unset.

### Windows SSH transport

By default Studio launches OpenSSH. Some Windows sessions authenticate but stall while streaming the worker over redirected pipes. For those hosts you can opt into an in-process Paramiko channel by creating `%LOCALAPPDATA%\Time Card Studio\Timing\direct-ssh.json` with an exact destination and key filename, for example `{"lab@timing.example":"studio_lab"}`. Use an explicitly verified entry for that host in the current user's `.ssh/known_hosts` and a dedicated key under `.ssh`. Store only the filename in the JSON file. The direct connection uses port 22 and the configured identity, bypassing SSH aliases, proxies and agent identities. Unknown or changed host keys are rejected. Remove the entry to use system OpenSSH again. Never include per-user SSH credentials or profiles in the build.

## Checks

Run `python3 -B -m unittest discover -s tests` and `node --test tests/*.test.mjs`. On each platform open all eight tools, step the Designer, compare servos and test exit. For a read-only host, check inventory and the PTPBox feed and stop all comparisons before closing Studio. The Windows capture path includes the embedded surface when it is ready. Use `TimeCardStudio.exe --demo --page=Workspace --capture=studio.png --capture-delay=8000`. On macOS use `--page=workspace` to select the page at launch.

### Public Windows packaging

Stage the runtime with `-PublicBuild` to omit private integrations. Pass that staging folder to MSBuild through `TimingRuntime`, build the remote bridge and package with `package-control-center-store.ps1 -SkipBuild` using the existing product identity. The Store packager rejects private evaluation modules. An ordinary build without the runtime remains available for driver and service CI.
