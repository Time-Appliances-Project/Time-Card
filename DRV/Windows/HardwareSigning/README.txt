Time Card Hardware Setup 1.53.0: external signing
Author: Ahmad Byagowi
Support: clk@wiwistamp.com

This bundle is for code signing, not for Microsoft driver resubmission. The
Microsoft-signed TimeCard-OCP 1.52 kernel package remains byte-for-byte intact.
The Store UI is a separate MSIX. Microsoft Store signs that MSIX after approval.
Do not place this installer or the driver in the MSIX.

Please sign the broker first. The installer must embed that signed broker,
then receive its own signature. Signing two already-built files independently
would leave the installer's embedded broker unsigned.

Option A, Windows SDK SignTool and an accessible organization certificate:

 .\Complete-Signing.ps1 -CertificateThumbprint YOUR_CERTIFICATE_THUMBPRINT -TimestampUrl YOUR_RFC3161_TIMESTAMP_URL

Use -MachineStore if the certificate is in LocalMachine\My. Private keys and
PINs remain in your normal signing environment. The script signs the broker,
validates the driver catalog and hashes, builds the production installer with
the signed broker, signs the installer, and verifies the returned files.

Option B, an existing signing pipeline or HSM:
1. Copy TimeCardBroker.unsigned.exe to TimeCardBroker.exe and sign that copy.
2. Run Complete-Signing.ps1 without certificate arguments. It verifies the
   signed broker and builds TimeCardHardwareSetup-1.53.0-x64.exe, unsigned.
3. Sign that installer using your normal signing pipeline.
4. Run Verify-ReturnedPackage.ps1.

The Windows .NET Framework compiler and Windows SDK SignTool are required.
No Visual Studio IDE or WDK driver rebuild is needed. Rebuilds use the supplied
bootstrap source, administrator manifest, icon, installer script, and original
Microsoft-signed driver files. Production compilation omits QUALIFICATION.

Please return:
- TimeCardBroker.exe, with its embedded Authenticode signature and timestamp.
- TimeCardHardwareSetup-1.53.0-x64.exe, signed and timestamped.
- TimeCardHardwareSetup.unsigned.exe for independent payload comparison.
- signing-result.json and verification.json.
- SignTool output or your signing pipeline's verification logs.

The verification script checks that signatures did not alter the qualified
executable payloads, that the installer embeds the returned signed broker, and
that its payload hashes match. Do not modify or resign the kernel driver. Keep the existing Store MSIX
identity and publisher unchanged. External Authenticode signing is separate
from that Store identity. The returned production signatures need timestamps.
After return, we will verify signatures, rerun installation and smoke tests,
and complete the Store submission against the qualified MSIX.
