#Requires -Version 5.1
[CmdletBinding()]
param()
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'out'
$q = "$out\signpath-input"
$returned = "$out\signpath-return"
$pin = Get-PublisherPin
Assert-SigningPair $q -Unsigned
Assert-SigningPair $returned
Assert-StudioIdentity "$q\TimeCardStudio.exe" "$q\TimeCardHardwareSetup-1.56.0-x64.exe" $pin
foreach ($name in 'TimeCardStudio.exe.config','THIRD_PARTY_NOTICES.md','MINICOD-LICENSE.txt') {
    Copy-Item -LiteralPath "$out\notices\$name" -Destination $q
}
& "$root\package-studio-offline.ps1" -SignPathBuild -QualifiedDirectory $q `
    -SignedSetup "$returned\TimeCardHardwareSetup-1.56.0-x64.exe" -SignedStudio "$returned\TimeCardStudio.exe"
$release = "$out\verified"
$null = New-Item -Type Directory -Path $release
Copy-Item "$out\TimeCardStudio-1.56.0-x64-offline.zip","$returned\TimeCardHardwareSetup-1.56.0-x64.exe" $release
Get-ChildItem -LiteralPath $release -File | Sort-Object Name | ForEach-Object {
    (Get-FileHash $_.FullName).Hash.ToLowerInvariant() + '  ' + $_.Name
} | Set-Content -Encoding ASCII "$out\SHA256SUMS.txt"
Move-Item "$out\SHA256SUMS.txt" $release
