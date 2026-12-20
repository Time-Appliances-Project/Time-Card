Time Card Hardware Setup 1.56.0 signing workflows
Author: Ahmad Byagowi
Support: clk@wiwistamp.com

This bundle is for code signing, not for Microsoft driver resubmission. The
Microsoft-signed TimeCard-OCP 1.52 kernel package remains byte-for-byte intact.
The Store UI is a separate MSIX. Microsoft Store signs that MSIX after approval.
Do not place this installer or the driver in the MSIX.

For Studio 1.56.3 with broker 1.56, follow ../SignPath/README.md.
Sign the broker first, then sign the installer and Studio. Keep the
original Microsoft-signed Time Card and TGPIO packages unchanged.

Legacy ASIX offline procedure

Use the installer-only procedure below to prepare the tested setup. For
the offline ZIP also build Studio with package-studio-offline.ps1 -BuildOnly.
Keep its unsigned files from out\offline-signing-input and the exact
qualified setup in a private directory. The offline launcher checks the
qualified setup payload and ASIX signing certificate. When rebuilding
setup, update QualifiedHash and QualifiedLength in PortableHardwareSetup.cs
from that new build before compiling and testing Studio.

Send both executables in one batch. Sign them independently with SHA-256
and a trusted RFC 3161 timestamp. Keep the filenames unchanged and return
both signed files. If the ASIX certificate has changed, verify the new
certificate independently before preparing the signing batch.

From DRV\Windows, run the following in Windows PowerShell 5.1. Keep
both signed files in Returned. Keep the unsigned TimeCardStudio.exe,
TimeCardStudio.exe.config, notices and qualified installer in Qualified.

 .\package-studio-offline.ps1 -SignedStudio .\Returned\TimeCardStudio.exe -SignedSetup .\Returned\TimeCardHardwareSetup-1.56.0-x64.exe -QualifiedDirectory .\Qualified

If the earlier signing request was already processed, use the returned
TimeCardControlCenter.exe path for -SignedStudio. Both app filenames
are checked against the same qualified TimeCardStudio.exe. The script writes
the app to out\TimeCardStudio-1.56.3-x64-offline.zip as TimeCardStudio.exe
and the config as TimeCardStudio.exe.config. It verifies all eight entries
against their inputs. The original files stay intact. Extract the ZIP into
a new folder, verify both signatures and launch TimeCardStudio.exe on
each supported board before publishing.

The Store app uses a separate build. Keep its executable name unchanged
because the broker checks the installed package path.

For TGPIO output with a hypervisor active, use the full signing workflow
with the new broker. Reusing broker 1.55 retains its output restriction,
including when the enclosing Hardware Setup has a newer version.

Standalone installer-only handoff with the previous broker

Use the verified ASIX-signed broker 1.55.0.0 with its original qualified
unsigned file. Check its signature, timestamp, hash and executable match.
Run Complete-Signing.ps1 without certificate arguments and qualify the
result on both boards. Send only the tested production installer, checksum
and short instructions for SHA-256 signing with a trusted RFC 3161 timestamp.
Retain the full build directory locally. Verify the returned installer in a
copy of that directory. The signer only needs to return the signed EXE.
The Microsoft-signed TGPIO 18.0.0.4 package also stays unchanged.

Full signing workflow for a new broker

The following steps apply only when a new broker needs a signature.
Sign the broker first. The installer must embed that signed broker,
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
   signed broker and builds TimeCardHardwareSetup-1.56.0-x64.exe, unsigned.
3. Sign that installer using your normal signing pipeline.
4. Run Verify-ReturnedPackage.ps1.

The Windows .NET Framework compiler and Windows SDK SignTool are required.
No Visual Studio IDE or WDK driver rebuild is needed. Rebuilds use the supplied
bootstrap source, administrator manifest, icon, installer script, and original
Microsoft-signed driver files. Production compilation omits QUALIFICATION.

Please return:
- TimeCardBroker.exe, with its embedded Authenticode signature and timestamp.
- TimeCardHardwareSetup-1.56.0-x64.exe, signed and timestamped.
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
