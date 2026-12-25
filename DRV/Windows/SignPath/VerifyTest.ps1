#Requires -Version 5.1
# Only for the isolated GitHub-hosted test workflow. Never install this certificate on a lab PC.
[CmdletBinding()]
param([Parameter(Mandatory)][ValidateSet('BuildSetup','VerifyBoth','BuildStudio','VerifyStudio')][string]$Step)
. "$PSScriptRoot\Checks.ps1"
if ($env:GITHUB_REPOSITORY -cne 'Time-Appliances-Project/Time-Card' -or
    $env:RUNNER_ENVIRONMENT -cne 'github-hosted' -or $env:GITHUB_REF -cne 'refs/heads/windows/tgpio-test-signing') {
    throw 'Expected the isolated GitHub-hosted test build'
}
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'out'
$broker = 'TimeCardBroker.exe'
$setup = 'TimeCardHardwareSetup-1.56.0-x64.exe'
# SHA-256 of the DER exported from the organization's Test certificate 2026.
$pin = 'CE9C67D8566CBB9B99122B47BA2C1175081C6000A51B5F2B082F893FBF250A44'
function Get-TestLeaf([string]$File) {
    $cert = [Security.Cryptography.X509Certificates.X509Certificate2]::new(
        [Security.Cryptography.X509Certificates.X509Certificate]::CreateFromSignedFile($File))
    $sha = [Security.Cryptography.SHA256]::Create()
    try { $id = [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-', '') }
    finally { $sha.Dispose() }
    if ($id -cne $pin -or $cert.Subject -cne $cert.Issuer) { throw 'Wrong test signer' }
    return $cert
}
function Assert-ExactFile([string]$Folder, [string]$Name) {
    $files = @(Get-ChildItem -LiteralPath $Folder -Force)
    if ($files.Count -ne 1 -or $files[0].Name -cne $Name -or $files[0].PSIsContainer -or
        ($files[0].Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "Unexpected contents in $Folder" }
}
function Confirm-Return([string]$Name, [string]$Kind) {
    $inputDir = "$out\$Kind-input"
    $returnDir = "$out\$Kind-return"
    Assert-ExactFile $inputDir $Name
    Assert-ExactFile $returnDir $Name
    $original = "$inputDir\$Name"
    $signed = "$returnDir\$Name"
    if ((Get-AuthenticodeSignature $original).Status -ne 'NotSigned') { throw 'Unexpected signed input' }
    Assert-SameExecutable $original $signed
    $leaf = Get-TestLeaf $signed
    $sig = Assert-Authenticode $signed
    if (!$sig.TimeStamperCertificate -or $sig.SignatureType -ne 'Authenticode' -or $sig.SignerCertificate.Thumbprint -cne $leaf.Thumbprint) {
        throw "Invalid test signature on $Name"
    }
    Write-Host "Verified $Name with pinned test certificate $pin. Timestamp present: $([bool]$sig.TimeStamperCertificate)"
    Get-FileHash $original,$signed | Format-List Hash,Path
}
$studio = 'TimeCardStudio.exe'
if ($Step -in 'BuildStudio','VerifyStudio') {
    # Bring forward only the four reviewed files from the prior hardware test.
    foreach ($kind in 'broker-input','broker-return','setup-input','setup-return') {
        Rename-Item -LiteralPath "$out\test-only-$kind" -NewName $kind
    }
    if ((Get-FileHash "$out\setup-return\$setup").Hash -cne $env:TEST_SETUP_SHA256) {
        throw 'Unexpected Hardware Setup test return'
    }
}
Assert-BrokerArtifact "$out\broker-input"
$signedBroker = "$out\broker-return\$broker"
Assert-ExactFile "$out\broker-return" $broker
Assert-SameExecutable "$out\broker-input\$broker" $signedBroker
$leaf = Get-TestLeaf $signedBroker
# Use the same leaf-only store as test-external-hardware-signing.ps1 on the disposable VM.
$store = [Security.Cryptography.X509Certificates.X509Store]::new('TrustedPeople','LocalMachine')
$store.Open('ReadWrite')
$added = $false
try {
    if ($store.Certificates.Contains($leaf)) { throw 'Unexpected pre-existing test trust' }
    $store.Add($leaf)
    $added = $true
    Confirm-Return $broker 'broker'
    if ($Step -eq 'BuildSetup') {
        $stage = "$out\test-stage"
        $null = New-Item -ItemType Directory -Path $stage,"$out\setup-input"
        Copy-Item "$out\broker-input\$broker" "$stage\TimeCardBroker.unsigned.exe"
        Copy-Item $signedBroker $stage
        @{ UnsignedBrokerSHA256 = (Get-FileHash "$out\broker-input\$broker").Hash } | ConvertTo-Json |
            Set-Content -Encoding ASCII "$stage\qualification.json"
        & "$PSScriptRoot\StagePayload.ps1" -Stage $stage
        & "$stage\Complete-Signing.ps1"
        Copy-Item "$stage\$setup" "$out\setup-input"
        $file = Get-Item "$out\setup-input\$setup"
        if ($file.VersionInfo.ProductName -cne 'Time Card Hardware Setup' -or
            $file.VersionInfo.FileVersion -cne '1.56.0.0' -or $file.VersionInfo.ProductVersion -cne '1.56.0.0' -or
            (Get-AuthenticodeSignature $file.FullName).Status -ne 'NotSigned') { throw 'Unexpected installer' }
        Get-FileHash $file.FullName | Format-List Hash,Path
    } else {
        Confirm-Return $setup 'setup'
        $file = Get-Item "$out\setup-return\$setup"
    }
    & "$PSScriptRoot\CheckPayload.ps1" -Setup $file.FullName -Broker $signedBroker
    if ($Step -eq 'VerifyStudio') {
        Confirm-Return $studio 'studio'
        & "$PSScriptRoot\CheckStudio.ps1" -Signed -Pin $pin
    }
} finally {
    try { if ($added) { $store.Remove($leaf) } } finally { $store.Close() }
}
if (Test-Path "Cert:\LocalMachine\TrustedPeople\$($leaf.Thumbprint)") { throw 'Test trust cleanup failed' }
Write-Host 'Ephemeral test trust removed. These files are for testing only.'
if ($Step -eq 'BuildStudio') {
    & "$PSScriptRoot\WriteIdentity.ps1" -Setup (Get-Item "$out\setup-input\$setup") -Pin $pin
    & "$root\package-studio-offline.ps1" -BuildOnly -SkipBuild -SignPathBuild
    $null = New-Item -ItemType Directory "$out\studio-input"
    Copy-Item "$out\offline-signing-input\$studio" "$out\studio-input"
    & "$PSScriptRoot\CheckStudio.ps1" -Pin $pin
}
