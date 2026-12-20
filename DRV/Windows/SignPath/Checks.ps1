#Requires -Version 5.1
. "$PSScriptRoot\..\HardwareSigning\SigningCommon.ps1"

function Get-PublisherPin {
    # Public certificate fingerprint reviewed with the source. Never learn it from a return.
    $path = Join-Path $PSScriptRoot 'publisher.sha256'
    if (!(Test-Path -LiteralPath $path -PathType Leaf)) { throw 'SignPath publisher certificate has not been approved' }
    $pin = (Get-Content -LiteralPath $path -Raw).Trim()
    if ($pin -notmatch '^[0-9A-Fa-f]{64}$' -or $pin -eq ('0' * 64)) { throw 'Invalid SignPath certificate SHA-256' }
    return $pin.ToUpperInvariant()
}

function Assert-FoundationSignature($Path, $Signature, [string]$Pin) {
    if ($Signature.Status -ne 'Valid' -or $Signature.SignatureType -ne 'Authenticode' -or
        !$Signature.TimeStamperCertificate -or !$Signature.SignerCertificate) {
        throw "Expected a valid timestamped Authenticode signature on $Path"
    }
    $cert = $Signature.SignerCertificate
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $fingerprint = [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-', '') }
    finally { $sha.Dispose() }
    if ($fingerprint -cne $Pin -or $cert.GetNameInfo('SimpleName', $false) -cne 'SignPath Foundation') {
        throw "Unexpected SignPath certificate on $Path"
    }
}

function Assert-SigningPair([string]$Directory, [switch]$Unsigned) {
    $products = @{
        'TimeCardStudio.exe' = 'Time Card Studio'
        'TimeCardHardwareSetup-1.56.0-x64.exe' = 'Time Card Hardware Setup'
    }
    $versions = @{ 'TimeCardStudio.exe'='1.56.1.0'; 'TimeCardHardwareSetup-1.56.0-x64.exe'='1.56.0.0' }
    $files = @(Get-ChildItem -LiteralPath $Directory -Force)
    if ($files.Count -ne 2) { throw 'The signing archive must contain exactly two files' }
    foreach ($file in $files) {
        if ($file.PSIsContainer -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
            $file.Name -cnotin $products.Keys -or $file.VersionInfo.ProductName -cne $products[$file.Name] -or
            $file.VersionInfo.FileVersion -cne $versions[$file.Name] -or $file.VersionInfo.ProductVersion -cne $versions[$file.Name]) {
            throw "Unexpected signing input or metadata on $($file.Name)"
        }
        if ($Unsigned -and (Get-AuthenticodeSignature -LiteralPath $file.FullName).Status -ne 'NotSigned') {
            throw 'Only freshly built, unsigned application and installer binaries are eligible'
        }
    }
}

function Assert-StudioIdentity([string]$Studio, [string]$Setup, [string]$Pin) {
    # Load by path so repeated checks of the same staged assembly can share a PowerShell session.
    $path = (Get-Item -LiteralPath $Studio).FullName
    $assembly = [Reflection.Assembly]::ReflectionOnlyLoadFrom($path)
    if ($assembly.Location -ne $path) { throw 'Unexpected Studio assembly location' }
    $type = $assembly.GetType('TimeCardControlCenter.PortableHardwareSetup', $true)
    $expected = @{
        Publisher = $Pin
        QualifiedHash = (Get-NormalizedPeHash $Setup)
        QualifiedLength = (Get-Item -LiteralPath $Setup).Length
    }
    foreach ($key in $expected.Keys) {
        if ($type.GetField($key, 'Static,NonPublic').GetRawConstantValue() -cne $expected[$key]) {
            throw "Studio did not embed the expected $key"
        }
    }
}

function Assert-BrokerArtifact([string]$Directory, [string]$Original, [switch]$Signed) {
    $files = @(Get-ChildItem -LiteralPath $Directory -Force)
    if ($files.Count -ne 1) { throw 'Expected exactly one broker file' }
    $item = $files[0]
    if ($item.PSIsContainer -or ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) -or
        $item.Name -cne 'TimeCardBroker.exe' -or $item.VersionInfo.FileDescription -cne 'Time Card Hardware Broker' -or
        $item.VersionInfo.ProductName -cne 'Time Card Hardware Setup' -or
        $item.VersionInfo.FileVersion -cne '1.56.0.0' -or $item.VersionInfo.ProductVersion -cne '1.56.0.0') {
        throw 'Unexpected broker filename or version metadata'
    }
    if ($Signed) {
        Assert-SameExecutable $Original $item.FullName
        Assert-FoundationSignature $item.FullName (Assert-Authenticode $item.FullName) (Get-PublisherPin)
    } elseif ((Get-AuthenticodeSignature -LiteralPath $item.FullName).Status -ne 'NotSigned') {
        throw 'Expected a fresh unsigned broker'
    }
}
