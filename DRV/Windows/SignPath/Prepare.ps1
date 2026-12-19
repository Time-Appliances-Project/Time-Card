#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ForSigning)
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'out'
$stage = Join-Path $out 'signpath-build'
$pin = if ($ForSigning) { Get-PublisherPin } else { '0' * 64 }
$null = New-Item -ItemType Directory -Path $stage

# Extract a single pinned component from the published installer. Do not run it.
$prior = Join-Path $stage 'HardwareSetup-1.55.exe'
$url = 'https://github.com/Time-Appliances-Project/Time-Card/releases/download/windows-studio-v1.55.0/TimeCardHardwareSetup-1.55.0-x64.exe'
Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $prior -TimeoutSec 120
if ((Get-FileHash $prior).Hash -ne 'AAB6EE6BB828BA81888613EC9DCEAAAF78176C67F3C04848D6F897B3211C4CC3') {
    throw 'Hardware Setup 1.55.0 digest mismatch'
}
$sig = Assert-Authenticode $prior
if (!$sig.TimeStamperCertificate -or $sig.SignatureType -ne 'Authenticode' -or
    $sig.SignerCertificate.Thumbprint -ne 'C2A048A48112DB11675154BCADEF66488F5B74C9') { throw 'Unexpected 1.55 installer signer' }
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
$assembly = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($prior))
$resource = $assembly.GetManifestResourceStream('TimeCardHardwareSetup.Payload')
$archive = [IO.Compression.ZipArchive]::new($resource, 'Read')
try {
    $entries = @($archive.Entries | Where-Object { $_.FullName.Replace('\','/') -ceq 'Broker/TimeCardBroker.exe' })
    if ($entries.Count -ne 1) { throw 'Missing or duplicate signed broker' }
    [IO.Compression.ZipFileExtensions]::ExtractToFile($entries[0], "$stage\TimeCardBroker.exe")
} finally { $archive.Dispose(); $resource.Dispose() }

# Only manifest-listed driver files are staged. Complete-Signing checks both
# catalogs and all hashes, including the signed broker, before compilation.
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
& "$stage\Complete-Signing.ps1" -ReusePublishedBroker
$setup = Get-Item "$stage\TimeCardHardwareSetup-1.56.0-x64.exe"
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
