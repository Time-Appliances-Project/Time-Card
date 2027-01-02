# Direct Time Card monitoring on Windows

Run this helper on the Windows PC containing the Time Card. It serves one card's clock and IMU readings to Time Card Studio on iPhone or iPad over HTTPS. No other computer needs to stay awake. The Python gateway remains available for multiple clocks, other hosts and receiver data.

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

## Pair and operate

1. Use a trusted network where the phone can reach the PC. If required, allow inbound TCP 9462 for this executable on the PC's specific interface and address, only from the phone's Wi-Fi IPv4 address. Do not forward the port to the internet.
2. Keep `identity.json` private on the PC. Transfer only the contents of `pairing.txt` privately to the phone. It contains the server address, certificate fingerprint and a bearer token. Never share or commit either file.
3. In Time Card Studio, open **Connect** on Wi-Fi. Select your PC if there are multiple cards. Tap **Paste** under **Paste & Connect** with the complete private code on the clipboard. Allow Local Network access if prompted. Only a successful verification replaces the saved pairing. To override discovery, use **Enter pairing code manually**, then **Verify and connect**.
4. Check **Clocks > 3D & IMU** for **Time Card**, the board name, chip, **LIVE CARD** and **Direct** with the PC address. Refresh delay is in **Connect**. Measurements are snapshots, not a high-rate stream.
5. For a foreground launch, stop with Ctrl+C. To restart after a reboot, repeat just the last command from the same directory. If you use an on-demand Task Scheduler task, start that task instead. If the phone address changes, update both the client argument and the matching firewall rule.

Every three seconds the helper sends a UDP notice on port 9463 to each configured phone IP. It contains only `TimeCardStudio/1` and the PC's private IPv4 address. No broadcast, inbound UDP rule on the PC, credentials or sensor readings are involved. The notice is not proof of identity. The app only connects using a trusted code. If routing blocks discovery, Paste still works without a notice as long as HTTPS is reachable.

The server binds to one private IPv4 address. Only authenticated `GET /v1/snapshot` requests from configured clients trigger reads, with a one-second cache. Selection and IMU reads run in the same local bridge process. A missing or mismatched card does not fall back to another card. A missing motion report leaves the clock visible without an old pose. No SSH connection, remote command execution or clock controls are exposed.

The certificate lasts 180 days. To rotate a pairing, change the PC address or switch to a different card, stop the host, move the old identity and pairing together to private storage, initialize a new pairing and pair again. Initialization does not replace an existing identity.
