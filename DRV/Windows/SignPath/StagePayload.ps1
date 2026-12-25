#Requires -Version 5.1
param([Parameter(Mandatory)][string]$Stage)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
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
