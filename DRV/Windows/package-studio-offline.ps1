#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$SignedSetup,
    [switch]$SkipBuild
)

$ErrorActionPreference = 'Stop'
$setup = Get-Item -LiteralPath $SignedSetup
$expected = 'AAB6EE6BB828BA81888613EC9DCEAAAF78176C67F3C04848D6F897B3211C4CC3'
if ($setup.Name -cne 'TimeCardHardwareSetup-1.55.0-x64.exe' -or
    (Get-FileHash -LiteralPath $setup.FullName).Hash -ne $expected -or
    (Get-AuthenticodeSignature -LiteralPath $setup.FullName).Status -ne 'Valid') {
    throw 'Provide the original signed Time Card Hardware Setup 1.55.0 release.'
}

if (-not $SkipBuild) {
    & (Join-Path $PSScriptRoot 'build-gui.cmd') release
    if ($LASTEXITCODE) { throw 'Studio build failed' }
}
$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
$builder = & $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' | Select-Object -First 1
if (!$builder) { throw 'Visual Studio MSBuild is required' }
& $builder "$PSScriptRoot\TimeCardControlCenter\TimeCardControlCenter.csproj" /t:Rebuild /p:Configuration=Release /p:Platform=AnyCPU /p:BundleHardwareSetup=true /nologo /verbosity:minimal
if ($LASTEXITCODE) { throw 'Offline Studio build failed' }

$portable = Join-Path $PSScriptRoot 'TimeCardControlCenter\bin\Portable'
$exe = Join-Path $portable 'TimeCardControlCenter.exe'
$version = ([Version](Get-Item $exe).VersionInfo.FileVersion).ToString(3)
$out = Join-Path $PSScriptRoot 'out'
$null = New-Item -Path $out -ItemType Directory -Force
$zip = Join-Path $out "TimeCardStudio-$version-x64-offline.zip"
$files = @($exe, ($exe + '.config'), "$portable\THIRD_PARTY_NOTICES.md", "$portable\MINICOD-LICENSE.txt",
    "$PSScriptRoot\..\..\LICENSE.md", "$PSScriptRoot\TimeCardControlCenter\TGPIO.md", $setup.FullName)
Compress-Archive -LiteralPath $files -DestinationPath $zip -Force
Get-FileHash -LiteralPath $zip
