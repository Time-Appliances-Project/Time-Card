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

# Only manifest-listed driver files are staged. Complete-Signing checks both
# catalogs and all hashes, including the broker, before compilation.
foreach ($bundle in @(
    @{ Name='Driver'; Source='1.52.0.0' },
    @{ Name='Tgpio'; Source='TGPIO-18.0.0.4' }
)) {
    $base = "$root\signed\$($bundle.Source)"
    $manifest = "$base.sha256.json"
    Copy-Item -LiteralPath $manifest -Destination "$stage\$($bundle.Name)-hashes.json"
    foreach ($entry in (Get-Content -Raw $manifest | ConvertFrom-Json).Files) {
        if ($entry.Path -notmatch '^[a-zA-Z0-9_.\\/-]+$' -or $entry.Path -match '(^[\\/]|\.\.)') { throw 'Invalid payload path' }
        $dest = "$stage\$($bundle.Name)\$($entry.Path)"
        $null = New-Item -Type Directory -Force -Path (Split-Path -Parent $dest)
        Copy-Item -LiteralPath "$base\$($entry.Path)" -Destination $dest
    }
}
$null = New-Item -ItemType Directory -Path "$stage\Source"
Copy-Item "$root\HardwareSigning\Complete-Signing.ps1","$root\HardwareSigning\SigningCommon.ps1",
    "$root\install-hardware-broker.ps1","$root\TimeCardHardwareSetup\LICENSES.txt" $stage
Copy-Item "$root\TimeCardHardwareSetup\Program.cs","$root\TimeCardHardwareSetup\HardwarePlan.cs",
    "$root\TimeCardHardwareSetup\app.manifest","$root\assets\timecard-app.ico" "$stage\Source"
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
