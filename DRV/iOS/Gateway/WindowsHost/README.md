# Direct Time Card monitoring on Windows

Run this helper on the Windows PC containing the Time Card. It serves a primary card's clock, IMU, sky map, board sensors and supported atomic diagnostics to iPhone or iPad over HTTPS. An optional secondary ART card can supply read-only mRO-50 status and, with a separate opt-in, timing, GNSS and board measurements. No other computer needs to stay awake.

## Build and check

Use a current Go toolchain (1.23 or newer). The helper uses only the standard library. From this folder on Windows:

```powershell
go test ./...
go build -trimpath -buildvcs=false -o TimeCardMobileHost.exe .
```

Install the executable in a private folder under the Windows user's local application data. Run it from that folder, with the same working directory on each start. Use a user with existing access to the card. The helper does not install a driver, configure sensors, change firewall rules or start on login.

The PC needs the IMU-capable `C:\Program Files\Time Card Studio\Remote Bridge\TimeCardRemoteBridge.exe` with `imu-read-v1` and `Fused IMU`. A clock-only bridge will not supply motion. To list card names and service IDs locally in PowerShell:

```powershell
$bridge = 'C:\Program Files\Time Card Studio\Remote Bridge\TimeCardRemoteBridge.exe'
$response = '{"op":"snapshot"}' | & $bridge | ConvertFrom-Json
$response.data.cards | Select-Object name,id,accessible
```

Use the numeric service ID exactly as printed, without a `pci-` prefix. In the example below, replace both addresses and the ID. Check for live readings before creating the pairing.

```powershell
$card = '12345'
$pc = '10.0.0.8'
$phone = '10.0.0.7'
.\TimeCardMobileHost.exe -service $card -check
.\TimeCardMobileHost.exe -bind $pc -service $card -init
.\TimeCardMobileHost.exe -bind $pc -service $card -client $phone
```

## Optional instruments

For an existing installation, stop the helper, back up its executable and replace only the executable. Keep the working directory, service ID, client restriction and pairing files unchanged. Do not repeat `-init`.

Use a Studio Remote Bridge with workspace support (`workspaces-v1`, `gnss-sky-v1` for sky). A clock-only or IMU-only bridge is insufficient for these instruments. The following are private, single-read checks, not server startup commands:

```powershell
.\TimeCardMobileHost.exe -service $card -check -check-view sensors
.\TimeCardMobileHost.exe -service $card -check -check-view sky
.\TimeCardMobileHost.exe -service $card -check -check-view sa53 -sa53
```

- Sensors uses the bridge's board sensor report. The helper filters missing or invalid channels, including failed CRCs and rail overflow where applicable.
- Sky consumes UART 0 data at the existing baud rate. Pause competing readers. The receiver needs to output UBX NAV-SAT and the card UART must match its rate (115200 on the tested WiWi system). Check this after reboot if necessary. A single check may return a buffered frame or no positions.
- SA53 is off by default. For a supported SA5x and bridge with `review-v1`, add `-sa53` to the normal server command only if all paired clients may request status. The check above or **Read once** sets the local UART 2 to 57600 baud, clears pending bytes and queries status. Pause other serial readers first. No SA53 query runs at startup or during polling.

### ART and dual-clock hosts

If the primary card is ART, its mRO-50 uses the read-only FPGA bridge without any SA53 option. To keep another card as primary and offer a specific ART to all paired clients, use its exact numeric service ID from the inventory above. Replace the example ID before use:

```powershell
$art = '67890'
.\TimeCardMobileHost.exe -service $card -art-service $art -check -check-view mro50
.\TimeCardMobileHost.exe -bind $pc -service $card -client $phone -art-service $art -sa53
```

Omit `-sa53` unless you intend to allow a confirmed read on the non-ART primary. The phone cannot choose an arbitrary card ID. Opening the ART instrument reads only the fixed ART service's oscillator status and paired phase through a separate read-only bridge. No adjustment, serial command or automatic fallback to another card is performed.

For a complete second card, also add `-art-instruments`. This grants every paired client access to timing and available measurements on that ART, including **passive UART 0 consumption** when GNSS is requested. It never enables SA53 on ART. The old `-art-service` option alone still exposes only mRO-50. Stop other serial readers before a sky check.

```powershell
.\TimeCardMobileHost.exe -service $card -art-service $art -art-instruments -check -check-view art-sky
.\TimeCardMobileHost.exe -bind $pc -service $card -client $phone -art-service $art -art-instruments -sa53
```

Choose **Switch** under the PC address in the app. The service suffix identifies the selected card. An empty ART sky report means there are no qualifying NAV-SAT positions yet. An I²C controller report alone is not a board temperature or power reading.

## Pair and operate

1. Use a trusted network where the phone can reach the PC. If required, allow inbound TCP 9462 for this executable on the PC's specific interface and address, only from the phone's Wi-Fi IPv4 address. Do not forward the port to the internet.
2. Keep `identity.json` private on the PC. Transfer only the contents of `pairing.txt` privately to the phone. It contains the server address, certificate fingerprint and a bearer token. Never share or commit either file.
3. In Time Card Studio, open **Connect** on Wi-Fi. Select your PC if there are multiple cards. Tap **Paste** under **Paste & Connect** with the complete private code on the clipboard. Allow Local Network access if prompted. Only a successful verification replaces the saved pairing. To override discovery, use **Enter pairing code manually**, then **Verify and connect**.
4. Check **Clocks > 3D & IMU** for **Time Card**, the board name, chip, **LIVE CARD** and **Direct** with the PC address. Refresh delay is in **Connect**. Measurements are snapshots, not a high-rate stream.
5. For a foreground launch, stop with Ctrl+C. To restart after a reboot, repeat just the last command from the same directory. If you use an on-demand Task Scheduler task, start that task instead. If the phone address changes, update both the client argument and the matching firewall rule.

Every three seconds the helper sends a UDP notice on port 9463 to each configured phone IP. It contains only `TimeCardStudio/1` and the PC's private IPv4 address. No broadcast, inbound UDP rule on the PC, credentials or sensor readings are involved. The notice is not proof of identity. The app only connects using a trusted code. If routing blocks discovery, Paste still works without a notice as long as HTTPS is reachable.

The server binds to one private IPv4 address. Configured clients must authenticate. `GET /v1/snapshot` uses a one-second cache scoped to the requested view. The optional `X-TimeCard-View` header accepts `sky`, `sensors` or `mro50`. Only with the extra opt-in does it accept `art`, `art-sky`, `art-sensors` or `art-mro50`. A missing or mismatched card does not fall back to another card. A missing motion report leaves the clock visible without an old pose.

For temporary troubleshooting only, `-observe-until` accepts a Unix timestamp up to 20 minutes ahead. The helper tries to create a new local `check-views.json` in the private working directory. Per view it records successful response counts, last response time, peak satellite count and whether an ART status was returned. It does not record addresses, tokens, service IDs or raw measurements. It removes this file at expiry while running. After a forced stop remove any leftover report manually. A server response does not prove the phone rendered it.

When enabled, the only other endpoint is an empty `POST /v1/sa53`, limited to one attempt per ten seconds. The local bridge runs with `--control` for this fixed query only. The helper checks the selected card, hardware type, lease and reviewed operation before applying it. The phone cannot supply a command, port, service ID or review token. Only selected numeric results and an issue count are returned. No SSH access, arbitrary serial commands or clock tuning controls are exposed.

The certificate lasts 180 days. To rotate a pairing, change the PC address or switch to a different card, stop the host, move the old identity and pairing together to private storage, initialize a new pairing and pair again. Initialization does not replace an existing identity.
