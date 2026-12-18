#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Package')]
param(
    [Parameter(Mandatory,ParameterSetName='Build')][switch]$BuildOnly,
    [Parameter(ParameterSetName='Build')][switch]$SkipBuild,
    [Parameter(Mandatory,ParameterSetName='Package')][string]$SignedSetup,
    [Parameter(Mandatory,ParameterSetName='Package')][string]$SignedStudio,
    [Parameter(Mandatory,ParameterSetName='Package')][string]$QualifiedDirectory
)
. (Join-Path $PSScriptRoot 'HardwareSigning\SigningCommon.ps1')
$out = Join-Path $PSScriptRoot 'out'
$null = New-Item -Path $out -ItemType Directory -Force
if ($BuildOnly) {
    if (!$SkipBuild) {
        & (Join-Path $PSScriptRoot 'build-gui.cmd') release
        if ($LASTEXITCODE) { throw 'Studio build failed' }
    }
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $builder = & $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' | Select-Object -First 1
    if (!$builder) { throw 'Visual Studio MSBuild is required' }
    & $builder "$PSScriptRoot\TimeCardControlCenter\TimeCardControlCenter.csproj" /t:Rebuild /p:Configuration=Release /p:Platform=AnyCPU /p:BundleHardwareSetup=true /nologo /verbosity:minimal
    if ($LASTEXITCODE) { throw 'Offline Studio build failed' }
    $portable = Join-Path $PSScriptRoot 'TimeCardControlCenter\bin\Portable'
    $stage = Join-Path $out 'offline-signing-input'
    $null = New-Item -Type Directory $stage -Force
    Copy-Item "$portable\TimeCardControlCenter.exe","$portable\TimeCardControlCenter.exe.config","$portable\THIRD_PARTY_NOTICES.md","$portable\MINICOD-LICENSE.txt" $stage -Force
    $app = [Reflection.Assembly]::ReflectionOnlyLoad([IO.File]::ReadAllBytes("$stage\TimeCardControlCenter.exe"))
    $null = $app.GetType('TimeCardControlCenter.PortableHardwareSetup',$true)
    Get-FileHash "$stage\TimeCardControlCenter.exe"
    return
}
# Only package complete signed returns. Never rebuild after signing.
$q=(Get-Item -LiteralPath $QualifiedDirectory).FullName
$studio=Get-Item -LiteralPath $SignedStudio
$setup=Get-Item -LiteralPath $SignedSetup
if ($studio.Name -cne 'TimeCardControlCenter.exe' -or $setup.Name -cne 'TimeCardHardwareSetup-1.56.0-x64.exe') {throw 'Unexpected return filenames'}
$files=@($studio.FullName,$setup.FullName,"$q\TimeCardControlCenter.exe.config","$q\THIRD_PARTY_NOTICES.md","$q\MINICOD-LICENSE.txt",
    "$PSScriptRoot\..\..\LICENSE.md","$PSScriptRoot\TimeCardControlCenter\GettingStarted.txt","$PSScriptRoot\TimeCardControlCenter\TGPIO.md")
foreach($file in $studio,$setup){
    $original=Join-Path $q $file.Name
    Assert-SameExecutable $original $file.FullName
    $sig=Assert-Authenticode $file.FullName
    if ($file.VersionInfo.FileVersion -ne '1.56.0.0' -or $sig.SignatureType -ne 'Authenticode' -or
        !$sig.TimeStamperCertificate -or $sig.SignerCertificate.Thumbprint -ne 'C2A048A48112DB11675154BCADEF66488F5B74C9') {
        throw 'Expected ASIX-signed, timestamped 1.56.0 binaries'
    }
}
# Run the actual Studio checks before archiving. This also rejects stale signed builds.
$app=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($studio.FullName))
$type=$app.GetType('TimeCardControlCenter.PortableHardwareSetup',$true)
$flags=[Reflection.BindingFlags]'Static,NonPublic'
$stream=[IO.File]::OpenRead($setup.FullName)
try {
    $type.GetMethod('VerifyBuild',$flags).Invoke($null,[object[]]@($stream))
    $stream.Position=0
    $type.GetMethod('VerifyPublisher',$flags).Invoke($null,[object[]]@($setup.FullName,$stream))
} finally { $stream.Dispose() }
$zip=Join-Path $out 'TimeCardStudio-1.56.0-x64-offline.zip'
Compress-Archive -LiteralPath $files -DestinationPath $zip -Force
Get-FileHash $zip
