#Requires -Version 5.1
# Read-only tests on the built files. All mutations use disposable copies.
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
. "$root\HardwareSigning\StudioArchive.ps1"
$pair = "$root\out\signpath-input"
$setup = "$pair\TimeCardHardwareSetup-1.56.0-x64.exe"
$app = "$pair\TimeCardStudio.exe"
$build = "$root\out\signpath-build"
$prior = "$build\HardwareSetup-1.55.exe"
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
    $signature = Assert-Authenticode $prior
    Expect-Rejection 'old ASIX signer' { Assert-FoundationSignature $prior $signature ('0' * 64) } 'Unexpected SignPath'
    Expect-Rejection 'missing timestamp' {
        Assert-FoundationSignature $app @{Status='Valid'; SignatureType='Authenticode'; TimeStamperCertificate=$null} ('0' * 64)
    } 'timestamped'
    if (!(Test-Path "$PSScriptRoot\publisher.sha256")) {
        Expect-Rejection 'unapproved certificate' { Get-PublisherPin } 'not been approved'
    }
    # Verify the production payload against the pinned broker and both repository manifests.
    $expected = @{ 'Broker/TimeCardBroker.exe' = (Get-FileHash "$build\TimeCardBroker.exe").Hash }
    foreach ($name in 'Driver','Tgpio') {
        foreach ($item in (Get-Content "$build\$name-hashes.json" -Raw | ConvertFrom-Json).Files) {
            $expected.Add("$name/" + $item.Path.Replace('\','/'), $item.SHA256)
        }
    }
    $expected.Add('install-hardware-broker.ps1', (Get-FileHash "$root\install-hardware-broker.ps1").Hash)
    $expected.Add('LICENSES.txt', (Get-FileHash "$root\TimeCardHardwareSetup\LICENSES.txt").Hash)
    Add-Type -AssemblyName System.IO.Compression
    $asm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($setup))
    $zip = [IO.Compression.ZipArchive]::new($asm.GetManifestResourceStream('TimeCardHardwareSetup.Payload'), 'Read')
    try {
        $items = @($zip.Entries | Where-Object Name)
        $count = $expected.Count
        if ($items.Count -ne $count + 1) { throw 'Unexpected payload size' }
        $reader = [IO.StreamReader]::new($zip.GetEntry('payload.json').Open())
        try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
        if ($manifest.Qualification -ne $false -or $manifest.Version -ne '1.56.0.0' -or
            $manifest.Files.Count -ne $count - 2) { throw 'Unexpected payload manifest' }
        foreach ($entry in $items) {
            $name = $entry.FullName.Replace('\','/')
            if ($name -ceq 'payload.json') { continue }
            $stream = $entry.Open()
            try { $hash = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
            if ($expected[$name] -ne $hash) { throw "Unexpected payload file $name" }
            $expected.Remove($name)
        }
        if ($expected.Count) { throw 'Missing payload files' }
        Write-Output "PASS checked $count embedded files"
    } finally { $zip.Dispose() }

    Copy-Item "$root\out\offline-signing-input\*" $temp -Force
    Write-StudioArchive -Destination "$temp\check.zip" -Studio $app -Setup $setup -QualifiedDirectory $temp -WindowsRoot $root -Foundation
    foreach ($doc in 'GettingStarted.txt','TGPIO.md') {
        if ((Get-Content "$temp\$doc" -Raw) -notmatch 'SignPath Foundation') { throw 'Wrong publisher instructions' }
    }
    Write-Output 'PASS offline archive and Foundation publisher instructions'
} finally { Remove-Item -LiteralPath $temp -Recurse -Force }
