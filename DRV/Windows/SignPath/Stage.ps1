#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ForSigning)
. "$PSScriptRoot\Checks.ps1"
$out = Join-Path (Split-Path -Parent $PSScriptRoot) 'out'
$pin = if ($ForSigning) { Get-PublisherPin } else { '0' * 64 }
$pair = Join-Path $out 'signpath-input'
$null = New-Item -ItemType Directory -Path $pair
Copy-Item "$out\offline-signing-input\TimeCardStudio.exe","$out\signpath-build\TimeCardHardwareSetup-1.56.0-x64.exe" $pair
Assert-SigningPair $pair -Unsigned
Assert-StudioIdentity "$pair\TimeCardStudio.exe" "$pair\TimeCardHardwareSetup-1.56.0-x64.exe" $pin
Get-FileHash "$pair\*.exe" | Format-List Hash,Path
