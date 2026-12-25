#Requires -Version 5.1
param([Parameter(Mandatory)][string]$Pin, [switch]$Signed)
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
$out = Join-Path $root 'out'
$kind = if ($Signed) { 'studio-return' } else { 'studio-input' }
$exe = "$out\$kind\TimeCardStudio.exe"
$setup = 'TimeCardHardwareSetup-1.56.0-x64.exe'
$inputSetup = "$out\setup-input\$setup"
$actualSetup = "$out\setup-return\$setup"
Assert-ExactFile "$out\$kind" 'TimeCardStudio.exe'
$meta = (Get-Item -LiteralPath $exe).VersionInfo
if ($meta.ProductName -cne 'Time Card Studio' -or $meta.FileVersion -cne '1.57.1.0' -or
    $meta.ProductVersion -cne '1.57.1.0') { throw 'Unexpected Studio version or product' }
if (!$Signed -and (Get-AuthenticodeSignature $exe).Status -ne 'NotSigned') {
    throw 'An unsigned Studio build is required'
}
Assert-StudioIdentity $exe $inputSetup $Pin
Write-Host "PASS TimeCardStudio.exe 1.57.1.0 installer identity and test publisher"
Get-FileHash $exe | Format-List Hash,Path
if ($Signed) {
    # Call the actual offline launcher's validation methods without launching Setup.
    $app = [Reflection.Assembly]::LoadFrom($exe)
    $type = $app.GetType('TimeCardControlCenter.PortableHardwareSetup',$true)
    $flags = [Reflection.BindingFlags]'Static,NonPublic'
    $stream = [IO.File]::OpenRead($actualSetup)
    try {
        $type.GetMethod('VerifyBuild',$flags).Invoke($null,[object[]]@($stream))
        $stream.Position = 0
        $type.GetMethod('VerifyPublisher',$flags).Invoke($null,[object[]]@($actualSetup,$stream))
    } finally { $stream.Dispose() }
    Write-Host 'PASS signed Studio accepted the exact signed Hardware Setup build and publisher'
    $bad = "$out\changed-setup.exe"
    $data = [IO.File]::ReadAllBytes($actualSetup)
    $data[1024] = $data[1024] -bxor 1
    [IO.File]::WriteAllBytes($bad,$data)
    $stream = [IO.File]::OpenRead($bad)
    try {
        try {
            $type.GetMethod('VerifyBuild',$flags).Invoke($null,[object[]]@($stream))
            throw 'Accepted a modified installer'
        } catch {
            if ($_.Exception.GetBaseException() -isnot [IO.InvalidDataException]) { throw }
            Write-Host 'PASS signed Studio rejected a modified installer'
        }
    } finally { $stream.Dispose(); Remove-Item -LiteralPath $bad }
}
$null = New-Item -ItemType Directory "$out\signpath-input"
Copy-Item -LiteralPath $exe -Destination "$out\signpath-input"
& "$root\tools\test-gnss-led.ps1" -Offline
