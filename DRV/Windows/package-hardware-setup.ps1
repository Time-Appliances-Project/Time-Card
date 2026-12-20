#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$DriverDirectory = (Join-Path $PSScriptRoot 'signed\1.52.0.0'),
    [string]$SigningCertificateThumbprint,
    [string]$TimestampUrl,
    [switch]$QualificationBuild
)
$ErrorActionPreference = 'Stop'
if (-not $QualificationBuild -and (-not $SigningCertificateThumbprint -or -not $TimestampUrl)) {
    throw 'Production packaging requires an Authenticode code-signing certificate and timestamp URL. Use -QualificationBuild for lab testing only.'
}
$signtool = Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe" | Sort-Object FullName -Descending | Select-Object -First 1 -ExpandProperty FullName
$vswhere = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\Installer\vswhere.exe"
$msbuild = & $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' | Select-Object -First 1
if (-not $msbuild -or -not $signtool) { throw 'Visual Studio MSBuild and Windows SDK SignTool are required' }
$driver = [IO.Path]::GetFullPath($DriverDirectory)
$expected = Get-Content -LiteralPath (Join-Path $PSScriptRoot 'signed\1.52.0.0.sha256.json') -Raw | ConvertFrom-Json
$actual = @(Get-ChildItem -LiteralPath $driver -File)
if ($actual.Count -ne @($expected.Files).Count) { throw 'The complete, unchanged signed driver package is required' }
foreach ($entry in $expected.Files) {
    if ($entry.Path -notmatch '^[a-z0-9_.-]+$' -or (Get-FileHash -LiteralPath (Join-Path $driver $entry.Path)).Hash -ne $entry.SHA256) { throw 'Signed driver package hash mismatch' }
}
$cat = Join-Path $driver 'timecard.cat'
& $signtool verify /pa /v $cat
if ($LASTEXITCODE -ne 0) { throw 'Microsoft driver catalog kernel signature validation failed' }
foreach ($file in $actual | Where-Object Extension -ne '.cat') {
    & $signtool verify /kp /c $cat $file.FullName
    if ($LASTEXITCODE -ne 0) { throw "Signed catalog membership validation failed: $($file.Name)" }
}
$tgpio = Join-Path $PSScriptRoot 'signed\TGPIO-18.0.0.4'
$tgpioHashes = Get-Content (Join-Path $PSScriptRoot 'signed\TGPIO-18.0.0.4.sha256.json') -Raw | ConvertFrom-Json
foreach ($entry in $tgpioHashes.Files) {
    if ((Get-FileHash (Join-Path $tgpio $entry.Path)).Hash -ne $entry.SHA256) { throw 'Signed TGPIO bundle hash mismatch' }
}
$tgpioDriver = Join-Path $tgpio 'releases\18.0.0.4\Driver'
foreach ($file in Get-ChildItem $tgpioDriver -File | Where-Object Extension -ne '.cat') {
    & $signtool verify /kp /c (Join-Path $tgpioDriver 'tgpio.cat') $file.FullName
    if ($LASTEXITCODE) { throw 'Microsoft TGPIO catalog membership validation failed' }
}
$broker = Join-Path $PSScriptRoot 'TimeCardBroker\bin\Release\TimeCardBroker.exe'
if (-not (Test-Path $broker)) { throw 'Build the hardware broker first with build-gui.cmd release' }
if (-not $QualificationBuild) {
    & $signtool sign /sha1 $SigningCertificateThumbprint /fd SHA256 /tr $TimestampUrl /td SHA256 $broker
    if ($LASTEXITCODE -ne 0) { throw 'Hardware broker signing failed' }
}
$out = Join-Path $PSScriptRoot 'out'
$stage = Join-Path $out 'hardware-setup-stage'
if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
$null = New-Item -ItemType Directory -Path (Join-Path $stage 'Driver'),(Join-Path $stage 'Broker') -Force
Copy-Item -LiteralPath $actual.FullName -Destination (Join-Path $stage 'Driver')
Copy-Item -LiteralPath $broker -Destination (Join-Path $stage 'Broker')
Copy-Item -LiteralPath $tgpio -Destination (Join-Path $stage 'Tgpio') -Recurse
if (Test-Path ($broker+'.config')) { Copy-Item -LiteralPath ($broker+'.config') -Destination (Join-Path $stage 'Broker') }
Copy-Item -LiteralPath (Join-Path $PSScriptRoot 'install-hardware-broker.ps1'),(Join-Path $PSScriptRoot 'TimeCardHardwareSetup\LICENSES.txt') -Destination $stage
$files = @(Get-ChildItem (Join-Path $stage 'Driver'),(Join-Path $stage 'Broker'),(Join-Path $stage 'Tgpio') -File -Recurse | ForEach-Object {
    [ordered]@{Path=$_.FullName.Substring($stage.Length+1);SHA256=(Get-FileHash $_.FullName).Hash}
})
[ordered]@{Version='1.56.0.0';DriverVersion='1.52.0.0';TgpioVersion='18.0.0.4';Qualification=[bool]$QualificationBuild;Files=$files} | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $stage 'payload.json') -Encoding UTF8
$payloadZip = Join-Path $out 'HardwareSetup.payload.zip'
if (Test-Path $payloadZip) { Remove-Item $payloadZip }
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $payloadZip -CompressionLevel Optimal
& $msbuild (Join-Path $PSScriptRoot 'TimeCardHardwareSetup\TimeCardHardwareSetup.csproj') /t:Rebuild /p:Configuration=Release /p:Platform=AnyCPU (('/p:QualificationBuild='+[bool]$QualificationBuild).ToLowerInvariant()) /nologo /v:minimal
if ($LASTEXITCODE -ne 0) { throw 'Hardware setup build failed' }
$exe = Join-Path $PSScriptRoot 'TimeCardHardwareSetup\bin\Release\TimeCardHardwareSetup.exe'
if (-not $QualificationBuild) {
    & $signtool sign /sha1 $SigningCertificateThumbprint /fd SHA256 /tr $TimestampUrl /td SHA256 $exe
    if ($LASTEXITCODE -ne 0) { throw 'Hardware setup signing failed' }
    & $signtool verify /pa $exe
    if ($LASTEXITCODE -ne 0) { throw 'Hardware setup signature validation failed' }
}
$suffix = if ($QualificationBuild) { '-qualification' } else { '' }
$destination = Join-Path $out "TimeCardHardwareSetup-1.56.0-x64$suffix.exe"
Copy-Item -LiteralPath $exe -Destination $destination -Force
[ordered]@{Package=$destination;SHA256=(Get-FileHash $destination).Hash;Qualification=[bool]$QualificationBuild;DriverVersion='1.52.0.0';BrokerVersion=(Get-Item -LiteralPath $broker).VersionInfo.FileVersion;DriverSignature='Microsoft Windows Hardware Compatibility Publisher';DriverUnchanged=$true} | ConvertTo-Json | Set-Content ($destination+'.json') -Encoding UTF8
Write-Output "Hardware setup package: $destination"
