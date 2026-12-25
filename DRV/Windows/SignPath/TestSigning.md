# Test signing the Windows hardware tools

This branch uses the [test workflow](../../../.github/workflows/windows-signpath-test.yml) for the hardware tools or standalone Studio. All test signatures use the self-signed **Test certificate 2026** for Time Card Studio and Hardware Setup [OSS]. These files are for signature verification only. Do not publish them, install the certificate on a workstation or use these artifacts as production inputs.

## Access and review

- The SignPath project is `Time-Card`. The `github-test` policy requires a trusted build from `Time-Appliances-Project/Time-Card`, branch `windows/tgpio-test-signing`, workflow `.github/workflows/windows-signpath-test.yml`. A dedicated CI user can submit to that policy only.
- Only the signing jobs use the GitHub environment `studio-signpath-test`. It is restricted to this branch with required review. Store the CI credential only as the environment secret `SIGNPATH_TEST_API_TOKEN`. The signing jobs have no source checkout. The compile, package and verification jobs have no signing credential.
- Use a new commit for a fresh run. Check the commit and tests, confirm the single expected file and its SHA-256 in each input archive, then approve the matching environment request. Reject unexpected sources, repeated attempts and stale artifacts.
- The first request uses [broker-156](broker-configuration.xml). A fresh Windows job checks the normalized executable, certificate fingerprint, Authenticode signature and both signed driver manifests. It builds the installer from source with that exact signed broker. The second request uses [setup-156](setup-configuration.xml).
- An independent Windows job checks both returned executables again and verifies every embedded file against the signed broker and repository inputs. Only disposable GitHub-hosted verification jobs briefly trust the pinned self-signed certificate. The certificate is removed in a cleanup block. The signing inputs and returns expire after one day.
- Before a test certificate rotation, export the public DER directly from SignPath, check its identity and review its SHA-256 in `VerifyTest.ps1`. Never derive the expected fingerprint from the returned files.

Production signing remains separate. This exercise does not change the production publisher pin, release policy, Microsoft Store package or driver signatures.

## Standalone Studio 1.57.1

A push whose head commit message includes `[studio-only]` selects the standalone test instead of the hardware jobs. The default hardware flow is unchanged. Use the same test branch and reviewer. This mode sends only `TimeCardStudio.exe` to [studio-1571](studio-configuration.xml). The companion files are separate.

Set `TEST_SETUP_RUN` and `TEST_SETUP_SHA256` together in the reviewed workflow to a successful hardware run and its returned installer digest. The hardware artifacts have a one-day lifetime. If they have expired, run the hardware flow again before preparing the Studio test. Both Studio jobs recheck the installer and broker signatures, executable contents and payload files against the repository.

Before signing, verify the app metadata, SHA-256 and binding to the approved hardware test. A fresh Windows worker checks the content and timestamped test signature after signing. It calls Studio's installer validation methods on the signed installer and a modified copy without starting installation. Both builds run offline GNSS replay. These checks do not authorize a production release.
