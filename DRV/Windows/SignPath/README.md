# Signing the Windows offline release

This workflow is staged for **Studio 1.56.1 x64, Hardware Setup 1.56.0 and broker 1.56.0**. Pushes to `windows/studio-signpath` and `windows/studio-1.56.1` run a dry run only. A manual run also defaults to a dry run. It requires no SignPath account, creates no signing request, uploads no executable and publishes nothing. Dry-run Studio embeds an unusable certificate fingerprint. Do not distribute it.

## Before approval

The integration branch triggers a dry run on push. Manual dispatch is available once the workflow reaches the default branch. In a clean checkout with Visual Studio 2022, the .NET Framework 4.7.2 targeting pack, Windows SDK and Windows PowerShell 5.1, run the following from `DRV/Windows` to rehearse the packaging steps.

```powershell
.\build-gui.cmd release
if ($LASTEXITCODE) { throw 'Desktop build failed' }
.\SignPath\Broker.ps1
.\SignPath\Prepare.ps1
.\package-studio-offline.ps1 -BuildOnly -SkipBuild -SignPathBuild
.\SignPath\Stage.ps1
.\SignPath\Test.ps1
.\tools\test-gnss-led.ps1 -Offline
```

Use a fresh checkout for another run. The staging scripts reject existing output folders. The rehearsal embeds the freshly compiled unsigned broker in a qualification-only installer. The launcher rejects unsigned installers. Test the qualification installer directly on a lab machine. Hardware Setup 1.55 does not provide the updated broker for timed outputs under a hypervisor.

Confirm that the Foundation covers the additional broker executable and accepts the unchanged Microsoft-signed driver packages. The initial application covered Studio and Hardware Setup. Keep signing disabled until all three executables and both configurations are approved.

## Enable only after acceptance

1. Confirm the [signing policy](../../../CODE_SIGNING.md), roles, MFA, Windows privacy link and applicable open-source licenses. Replace the pending status and proposed roles with the approved details. Link the policy from the project homepage, download pages and each newly signed release. Keep the signing credit specific to the releases it covers.
2. In SignPath, restrict the trusted source to the Time Appliances Project's [Time-Card repository](https://github.com/Time-Appliances-Project/Time-Card), GitHub-hosted builds and protected `refs/heads/master`. Require source verification, the reviewed workflow, no reruns and manual release approval. Review any requested GitHub App access before enabling it. Configure a submitter without approval rights. Import [broker-configuration.xml](broker-configuration.xml) for the broker ZIP and [artifact-configuration.xml](artifact-configuration.xml) for the Studio and Setup ZIP. Require a trusted timestamp on each Authenticode signature.
3. Obtain the **public leaf signing certificate** through an authenticated SignPath channel. Confirm the publisher name and SHA-256 fingerprint independently. On Windows, export the leaf as DER and run `Get-FileHash .\publisher.cer -Algorithm SHA256`. Commit only its 64 hexadecimal hash characters in `DRV/Windows/SignPath/publisher.sha256` through review. No private key or token belongs in Git. A renewal needs another reviewed pin and rebuild. The current checks expect the exact simple name `SignPath Foundation`.
4. Protect the release branch and require review for changes to workflows, scripts, the certificate fingerprint and packaging inputs. Create the [GitHub environment](https://docs.github.com/en/actions/how-tos/deploy/configure-and-manage-deployments/manage-environments) `studio-signpath` restricted to the protected master branch. Configure required reviewers. Use the following settings supplied by SignPath. Never put the token in a repository-wide secret, workflow input or log.

| Location | Name | Value |
| --- | --- | --- |
| Environment secret | `SIGNPATH_API_TOKEN` | Submitter token scoped to the approved project and policy |
| Environment variable | `SIGNPATH_ORGANIZATION_ID` | Assigned organization ID |
| Environment variable | `SIGNPATH_PROJECT_SLUG` | Approved project slug |
| Environment variable | `SIGNPATH_SIGNING_POLICY_SLUG` | Manual release policy slug |
| Environment variable | `SIGNPATH_BROKER_CONFIGURATION_SLUG` | Approved single-broker ZIP configuration slug |
| Environment variable | `SIGNPATH_ARTIFACT_CONFIGURATION_SLUG` | Approved two-file ZIP configuration slug |
| Repository variable | `STUDIO_SIGNPATH_ENABLED` | Leave absent or false until every check above passes. Set to `true` last. |

## Rehearse, approve and verify

1. Run **Time Card Studio offline signing** from master with **sign** unchecked. Confirm that the build succeeds and both signing jobs are skipped. Verify all three product names and versions in the XML files match the compiled resources. Confirm WiWi GNSS replay, channel mapping and OUT15 fault checks pass on the staged offline executable.
2. Start a **new** run with **sign** selected. First verify the commit and broker hash. The next job checks the signed broker against the original executable, builds the production installer and compiles Studio with its normalized hash, length and publisher pin. Review the two new hashes before approving the second request. Confirm the same run, branch, source, filenames and hashes in SignPath. Reject any unexpected request. SignPath approval has a one-hour wait window. Cancel stale requests in SignPath before starting another run.
3. The signing token is passed only to the pinned SignPath action. The configuration and licenses travel in a separate artifact. The unsigned inputs expire after one day. The verified candidate artifact contains the offline ZIP, standalone installer and SHA256SUMS.txt for seven days. GitHub Actions artifacts in a public repository may be accessible to others. No GitHub release, Store upload or driver submission occurs.
4. Independently verify Windows trust, all three timestamps, the expected publisher and checksums. Test a clean setup, cancel and retry, upgrade, repair and removal on both supported motherboards. Check standard-user broker access, saved permissions and WiWi and ART monitoring. Only then consider a separate release with the credit below.

For the first live return, verify the Foundation's actual certificate name, file metadata, timestamp and PE layout. If any check fails, withhold the release. Disable `STUDIO_SIGNPATH_ENABLED`, suspend pending requests, and investigate. Do not bypass trust checks or accept a replacement certificate from the returned files.

## Release note for verified Foundation-signed downloads

> [Code signing policy](https://github.com/Time-Appliances-Project/Time-Card/blob/master/CODE_SIGNING.md)
>
> Free code signing provided by [SignPath.io](https://signpath.io/), certificate by [SignPath Foundation](https://signpath.org/).
>
> Verify that Windows identifies SignPath Foundation as the publisher of Time Card Studio and Time Card Hardware Setup. Verify the same publisher on the installed broker. The drivers retain Microsoft signatures.

Reference material includes the [Foundation conditions](https://signpath.org/terms), [GitHub integration](https://docs.signpath.io/trusted-build-systems/github) and [artifact configuration](https://docs.signpath.io/artifact-configuration/).
