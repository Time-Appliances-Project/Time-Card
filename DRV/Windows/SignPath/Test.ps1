#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ForSigning)
# Read-only tests on the built files. All mutations use disposable copies.
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
. "$root\HardwareSigning\StudioArchive.ps1"
$pair = "$root\out\signpath-input"
$setup = "$pair\TimeCardHardwareSetup-1.56.0-x64.exe"
$app = "$pair\TimeCardStudio.exe"
$build = "$root\out\signpath-build"
$brokerDir = "$root\out\broker-input"
$broker = "$brokerDir\TimeCardBroker.exe"
Assert-BrokerArtifact $brokerDir
if ($ForSigning) {
    Assert-BrokerArtifact "$root\out\broker-return" -Original $broker -Signed
    $broker = "$root\out\broker-return\TimeCardBroker.exe"
}
if ((Get-FileHash $broker).Hash -ne (Get-FileHash "$build\TimeCardBroker.exe").Hash) { throw 'Wrong embedded broker' }
function Expect-Rejection([string]$Name, [scriptblock]$Check, [string]$Expected) {
    try { & $Check }
    catch {
        if ($_.Exception.Message -notmatch $Expected) { throw }
        Write-Output "PASS rejected $Name"
        return
    }
    throw "Accepted $Name"
}
$temp = Join-Path ([IO.Path]::GetTempPath()) ([Guid]::NewGuid().ToString())
$null = New-Item -Type Directory -Path $temp
try {
    Assert-SigningPair $pair -Unsigned
    # Catch stale SignPath configuration during rehearsal, before requesting signatures.
    [xml]$config = Get-Content -LiteralPath "$PSScriptRoot\artifact-configuration.xml" -Raw
    $targets = @($config.'artifact-configuration'.'zip-file'.'pe-file')
    if ($targets.Count -ne 2) { throw 'Expected two SignPath configuration targets' }
    foreach ($file in (Get-ChildItem -LiteralPath $pair -File)) {
        $match = @($targets | Where-Object { $_.path -ceq $file.Name })
        if ($match.Count -ne 1 -or $match[0].'product-name' -cne $file.VersionInfo.ProductName -or
            $match[0].'product-version' -cne $file.VersionInfo.ProductVersion -or
            $match[0].'file-version' -cne $file.VersionInfo.FileVersion) {
            throw "SignPath configuration does not match $($file.Name)"
        }
    }
    Copy-Item "$pair\*" $temp
    Assert-SigningPair $temp -Unsigned
    Set-Content "$temp\other.dll" 'unexpected'
    Expect-Rejection 'extra signing target' { Assert-SigningPair $temp } 'exactly two'
    Remove-Item "$temp\other.dll"
    Remove-Item "$temp\TimeCardStudio.exe"
    Expect-Rejection 'missing application' { Assert-SigningPair $temp } 'exactly two'
    Copy-Item $setup "$temp\TimeCardStudio.exe"
    Expect-Rejection 'renamed installer' { Assert-SigningPair $temp } 'metadata'
    $bytes = [IO.File]::ReadAllBytes($setup)
    $bytes[1024] = $bytes[1024] -bxor 1
    [IO.File]::WriteAllBytes("$temp\changed.exe", $bytes)
    Expect-Rejection 'modified installer' { Assert-SameExecutable $setup "$temp\changed.exe" } 'differs'
    Expect-Rejection 'unsigned return' { Assert-Authenticode $app } 'Signature verification failed'
    $scratch = New-Item -ItemType Directory "$temp\broker"
    Copy-Item $setup "$scratch\TimeCardBroker.exe"
    Expect-Rejection 'installer renamed as broker' { Assert-BrokerArtifact $scratch } 'metadata'
    Copy-Item "$brokerDir\TimeCardBroker.exe" $scratch -Force
    Expect-Rejection 'unsigned broker return' { Assert-BrokerArtifact $scratch -Original "$brokerDir\TimeCardBroker.exe" -Signed } 'Signature verification failed'
    Set-Content "$scratch\extra.dll" 'unexpected'
    Expect-Rejection 'extra broker input' { Assert-BrokerArtifact $scratch } 'exactly one'
    Remove-Item $scratch -Recurse -Force
    Expect-Rejection 'missing timestamp' {
        Assert-FoundationSignature $app @{Status='Valid'; SignatureType='Authenticode'; TimeStamperCertificate=$null} ('0' * 64)
    } 'timestamped'
    $other = (Get-AuthenticodeSignature "$build\Driver\timecard.cat").SignerCertificate
    if (!$other) { throw 'Missing driver catalog signer' }
    Expect-Rejection 'unrelated signer' {
        Assert-FoundationSignature $app @{Status='Valid'; SignatureType='Authenticode'; TimeStamperCertificate=$other; SignerCertificate=$other} ('0' * 64)
    } 'Unexpected SignPath certificate'
    if (!(Test-Path "$PSScriptRoot\publisher.sha256")) {
        Expect-Rejection 'unapproved certificate' { Get-PublisherPin } 'not been approved'
    }
    & "$PSScriptRoot\CheckPayload.ps1" -Setup $setup -Broker $broker -Qualification:(!$ForSigning)

    Copy-Item "$root\out\offline-signing-input\*" $temp -Force
    Write-StudioArchive -Destination "$temp\check.zip" -Studio $app -Setup $setup -QualifiedDirectory $temp -WindowsRoot $root -Foundation
    foreach ($doc in 'GettingStarted.txt','TGPIO.md') {
        if ((Get-Content "$temp\$doc" -Raw) -notmatch 'SignPath Foundation') { throw 'Wrong publisher instructions' }
    }
    Write-Output 'PASS offline archive and Foundation publisher instructions'
} finally { Remove-Item -LiteralPath $temp -Recurse -Force }
