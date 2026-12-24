#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ForSigning)
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'out'
$stage = Join-Path $out 'signpath-build'
$pin = if ($ForSigning) { Get-PublisherPin } else { '0' * 64 }
$null = New-Item -ItemType Directory -Path $stage

$brokerInput = "$out\broker-input"
Assert-BrokerArtifact $brokerInput
$original = "$brokerInput\TimeCardBroker.exe"
Copy-Item -LiteralPath $original -Destination "$stage\TimeCardBroker.unsigned.exe"
if ($ForSigning) {
    # Only an authenticated return matching this run's exact unsigned PE may be embedded.
    Assert-BrokerArtifact "$out\broker-return" -Original $original -Signed
    Copy-Item -LiteralPath "$out\broker-return\TimeCardBroker.exe" -Destination $stage
    @{ UnsignedBrokerSHA256 = (Get-FileHash $original).Hash } | ConvertTo-Json |
        Set-Content -Encoding ASCII "$stage\qualification.json"
} elseif (Test-Path "$out\broker-return") { throw 'Dry run cannot consume a signed broker' }

& "$PSScriptRoot\StagePayload.ps1" -Stage $stage
& "$stage\Complete-Signing.ps1" -QualificationBuild:(!$ForSigning)
$suffix = if ($ForSigning) { '' } else { '-qualification' }
$setup = Get-Item "$stage\TimeCardHardwareSetup-1.56.0-x64$suffix.exe"
$hash = Get-NormalizedPeHash $setup.FullName
if ($setup.Length % 8 -ne 0) { throw 'Unexpected installer alignment' }
@"
namespace TimeCardControlCenter {
    internal static partial class PortableHardwareSetup {
        private const string QualifiedHash = "$hash";
        private const int QualifiedLength = $($setup.Length);
        private const string Publisher = "$pin";
    }
}
"@ | Set-Content -Encoding ASCII -Path "$out\SignPathIdentity.cs"
Write-Output "Bound Studio to installer payload $hash"
