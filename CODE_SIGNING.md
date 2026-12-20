# Code signing policy

Time Appliances Project | Time Card Studio and Time Card Hardware Setup for Windows

**Application pending.** We applied to SignPath Foundation for Studio and Hardware Setup. The proposed release also requires approval for the hardware broker before signing can begin. No current download is represented as signed by the Foundation. Check the release notes for the publisher of each download.

## What to check before running a download

Get the [Windows releases](https://github.com/Time-Appliances-Project/Time-Card/releases) from this project. Compare the downloaded file's SHA-256 with the checksum in the release. Extract the offline ZIP into a new folder. Open **Properties > Digital Signatures** on each executable and check the publisher, signature status and timestamp. If a signature is missing, invalid or different from the release notes, stop and contact [project support](mailto:clk@wiwistamp.com).

| Distribution | Signing scope |
| --- | --- |
| Offline Studio and Hardware Setup | The second request covers `TimeCardStudio.exe` and the versioned `TimeCardHardwareSetup-*-x64.exe`. Each release specifies the exact installer filename. |
| Existing Hardware Setup 1.55 and embedded broker 1.55 | ASIX Electronics Corporation. This is the existing release. |
| Hardware broker 1.56 | The first proposed Foundation request covers `TimeCardBroker.exe`. The installer embeds the verified signed broker. |
| Time Card and TGPIO drivers | Microsoft driver signing is separate. The workflow verifies the existing driver packages and leaves their signatures intact. |
| [Microsoft Store](https://apps.microsoft.com/detail/9NQJ789T89VQ) | Microsoft handles the Store MSIX signature. The offline installer is distributed separately. |

## Responsibilities and release controls

These are the proposed roles for the first Foundation release. Confirm assignments before activation.

- **Committers and reviewers** are the Time Appliances Project maintainers with write access to this repository, including [Ahmad Byagowi](https://github.com/ahmadexp). Maintainers review outside contributions, build scripts, workflow permissions, dependencies and changes to the signing policy.
- **Release approver** is [Ahmad Byagowi](https://github.com/ahmadexp). Each signing request requires a manual decision in SignPath after reviewing the source revision, test results, artifact names, hashes and release version. The automated submitter cannot approve requests.
- All signing team members must use multi-factor authentication on GitHub and SignPath. Access is limited to active maintainers and removed when responsibilities change.

A release starts from a reviewed commit on the protected release branch. GitHub Actions builds the broker from source and records its hash. After the first approval, the build verifies the signed broker, embeds it in Hardware Setup and binds Studio to that installer. The second request covers Studio and Hardware Setup. SignPath verifies build origin for both requests. Each return must match the original executable contents and carry a valid timestamped signature from the approved certificate. A successful workflow produces a candidate for hardware testing. Publishing requires a separate release decision.

For releases explicitly identified as Foundation-signed, the credit is **Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/)**.

## Privacy and reporting

Hardware readings, GNSS data, profiles and diagnostic files are processed locally. Remote connections use the host you select. You decide whether to share exported diagnostics. See the [Windows privacy policy](https://cdn.storeedgefd.dsx.mp.microsoft.com/wus2/privacy-policy-storage/96081950/00013773155154780689/1152921505702447866/privacy_policy_6847158b-c915-4211-950b-84b9931ef8f7.txt), published under the previous app name. Release signing does not transmit user hardware data to SignPath.

Report a suspicious release privately to [project support](mailto:clk@wiwistamp.com) with the release URL, filename and SHA-256. Omit location data and device identifiers. Maintainers will suspend affected signing, investigate the build and coordinate removal or revocation with the signing provider when needed.
