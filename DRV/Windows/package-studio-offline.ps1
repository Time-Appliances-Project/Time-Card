#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName='Package')]
param(
    [Parameter(Mandatory,ParameterSetName='Build')][switch]$BuildOnly,
    [switch]$SignPathBuild,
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
    & $builder "$PSScriptRoot\TimeCardControlCenter\TimeCardControlCenter.csproj" /t:Rebuild /p:Configuration=Release /p:Platform=AnyCPU /p:BundleHardwareSetup=true "/p:SignPathBuild=$([bool]$SignPathBuild)" /nologo /verbosity:minimal
    if ($LASTEXITCODE) { throw 'Offline Studio build failed' }
    $portable = Join-Path $PSScriptRoot 'TimeCardControlCenter\bin\Portable'
    $stage = Join-Path $out 'offline-signing-input'
    $null = New-Item -Type Directory $stage -Force
    foreach ($suffix in '', '.config') {
        Copy-Item -LiteralPath "$portable\TimeCardControlCenter.exe$suffix" -Destination "$stage\TimeCardStudio.exe$suffix" -Force
        # An incremental build can leave the old filename in this generated directory.
        $legacy = "$stage\TimeCardControlCenter.exe$suffix"
        if (Test-Path -LiteralPath $legacy) { Remove-Item -LiteralPath $legacy -Force }
    }
    Copy-Item "$portable\THIRD_PARTY_NOTICES.md","$portable\MINICOD-LICENSE.txt" $stage -Force
    # SignPath staging checks the final copy and its embedded installer identity.
    if (!$SignPathBuild) {
        $app = [Reflection.Assembly]::ReflectionOnlyLoad([IO.File]::ReadAllBytes("$stage\TimeCardStudio.exe"))
        $null = $app.GetType('TimeCardControlCenter.PortableHardwareSetup',$true)
    }
    Get-FileHash "$stage\TimeCardStudio.exe"
    return
}
# Only package complete signed returns. Never rebuild after signing.
$q=(Get-Item -LiteralPath $QualifiedDirectory).FullName
$studio=Get-Item -LiteralPath $SignedStudio
$setup=Get-Item -LiteralPath $SignedSetup
if ($studio.Name -cnotin @('TimeCardStudio.exe','TimeCardControlCenter.exe') -or $setup.Name -cne 'TimeCardHardwareSetup-1.56.0-x64.exe') {throw 'Unexpected return filenames'}
if ($SignPathBuild) {
    . (Join-Path $PSScriptRoot 'SignPath\Checks.ps1')
    $pin = Get-PublisherPin
}
foreach($file in $studio,$setup){
    # Both ASIX handoffs used identical Studio bytes. Always verify against the same baseline.
    $original=if ($file -eq $studio) { Join-Path $q 'TimeCardStudio.exe' } else { Join-Path $q $setup.Name }
    Assert-SameExecutable $original $file.FullName
    $sig=Assert-Authenticode $file.FullName
    if ($SignPathBuild) {
        Assert-FoundationSignature $file.FullName $sig $pin
        continue
    }
    $expectedVersion = if ($file -eq $studio) { '1.56.3.0' } else { '1.56.0.0' }
    if ($file.VersionInfo.FileVersion -ne $expectedVersion -or $sig.SignatureType -ne 'Authenticode' -or
        !$sig.TimeStamperCertificate -or $sig.SignerCertificate.Thumbprint -ne 'C2A048A48112DB11675154BCADEF66488F5B74C9') {
        throw 'Expected ASIX-signed, timestamped Studio 1.56.3 and Setup 1.56.0'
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
# The legacy ASIX handoff has its own pinned Studio version.
$archiveVersion = if ($SignPathBuild) { '1.57.1' } else { '1.56.3' }
$zip=Join-Path $out "TimeCardStudio-$archiveVersion-x64-offline.zip"
. (Join-Path $PSScriptRoot 'HardwareSigning\StudioArchive.ps1')
Write-StudioArchive -Destination $zip -Studio $studio.FullName -Setup $setup.FullName `
    -QualifiedDirectory $q -WindowsRoot $PSScriptRoot -Foundation:$SignPathBuild
Get-FileHash $zip
