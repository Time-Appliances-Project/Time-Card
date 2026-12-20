#Requires -Version 5.1
[CmdletBinding()]
param([string]$CertificateThumbprint,[string]$TimestampUrl,[switch]$MachineStore,[string]$SignTool,[switch]$ReusePublishedBroker,[switch]$QualificationBuild)
. (Join-Path $PSScriptRoot 'SigningCommon.ps1')
if(-not $SignTool){$SignTool=Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe"|Sort-Object FullName -Descending|Select-Object -First 1 -ExpandProperty FullName}
if(-not $SignTool){throw 'Windows SDK SignTool is required'}
if($CertificateThumbprint -and -not $TimestampUrl){throw 'Specify the RFC3161 timestamp URL for production signing'}
function Sign-Code([string]$Path) {
 if($CertificateThumbprint){
  $options=@('sign','/sha1',$CertificateThumbprint,'/fd','SHA256','/tr',$TimestampUrl,'/td','SHA256')
  if($MachineStore){$options+='/sm'}
  & $SignTool @options $Path
  if($LASTEXITCODE -ne 0){throw 'Code signing failed'}
 }
}
$original=Join-Path $PSScriptRoot 'TimeCardBroker.unsigned.exe'
$broker=Join-Path $PSScriptRoot 'TimeCardBroker.exe'
if ($QualificationBuild) {
    if ($ReusePublishedBroker -or $CertificateThumbprint -or $TimestampUrl -or $MachineStore) { throw 'Qualification cannot sign or reuse a production broker' }
    if ((Get-AuthenticodeSignature $original).Status -ne 'NotSigned') { throw 'Expected unsigned lab broker' }
    $expected = @{ UnsignedBrokerSHA256 = (Get-FileHash $original).Hash }
    Copy-Item $original $broker -ErrorAction Stop
} elseif ($ReusePublishedBroker) {
    if ($CertificateThumbprint -or $TimestampUrl -or $MachineStore) { throw 'Published broker must never be re-signed' }
    if ((Get-FileHash -LiteralPath $broker).Hash -ne '72E8EBE1BCD1906BAB7DCD2A080D20B4B89C0ECB11368F7BD16F97B5CBBFCFF1') {
        throw 'Expected the unchanged signed broker from Hardware Setup 1.55.0'
    }
    $signature = Assert-Authenticode $broker
    if (!$signature.TimeStamperCertificate -or $signature.SignatureType -ne 'Authenticode' -or
        $signature.SignerCertificate.Thumbprint -ne 'C2A048A48112DB11675154BCADEF66488F5B74C9') { throw 'Unexpected broker signer' }
    # This path verifies the published file directly. There is no local unsigned broker input.
    $expected = @{ UnsignedBrokerSHA256 = $null }
} else {
    $expected=Get-Content (Join-Path $PSScriptRoot 'qualification.json') -Raw|ConvertFrom-Json
    if((Get-FileHash $original).Hash -ne $expected.UnsignedBrokerSHA256){throw 'Qualified broker source hash mismatch'}
    if(!(Test-Path $broker)){Copy-Item $original $broker}
    Assert-SameExecutable $original $broker
    Sign-Code $broker
    $null=Assert-Authenticode $broker
    Assert-SameExecutable $original $broker
}
$driver=Join-Path $PSScriptRoot 'Driver'
$driverHashes=Get-Content (Join-Path $PSScriptRoot 'driver-hashes.json') -Raw|ConvertFrom-Json
foreach($entry in $driverHashes.Files){if((Get-FileHash (Join-Path $driver $entry.Path)).Hash -ne $entry.SHA256){throw 'Certified driver package changed'}}
$catalog=Join-Path $driver 'timecard.cat'
foreach($file in Get-ChildItem $driver -File|Where-Object Extension -ne '.cat'){
 & $SignTool verify /kp /c $catalog $file.FullName
 if($LASTEXITCODE -ne 0){throw 'Certified catalog membership validation failed'}
}
$tgpio=Join-Path $PSScriptRoot 'Tgpio'
$tgpioHashes=Get-Content (Join-Path $PSScriptRoot 'tgpio-hashes.json') -Raw|ConvertFrom-Json
foreach($entry in $tgpioHashes.Files){if((Get-FileHash (Join-Path $tgpio $entry.Path)).Hash -ne $entry.SHA256){throw 'Qualified TGPIO bundle changed'}}
$tgpioDriver=Join-Path $tgpio 'releases\18.0.0.4\Driver'
foreach($file in Get-ChildItem $tgpioDriver -File|Where-Object Extension -ne '.cat'){
 & $SignTool verify /kp /c (Join-Path $tgpioDriver 'tgpio.cat') $file.FullName
 if($LASTEXITCODE){throw 'Certified TGPIO catalog validation failed'}
}
$stage=Join-Path $PSScriptRoot ('build-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path (Join-Path $stage 'Driver'),(Join-Path $stage 'Broker') -Force
Copy-Item (Join-Path $driver '*') (Join-Path $stage 'Driver')
Copy-Item $broker (Join-Path $stage 'Broker\TimeCardBroker.exe')
Copy-Item $tgpio (Join-Path $stage 'Tgpio') -Recurse
Copy-Item (Join-Path $PSScriptRoot 'install-hardware-broker.ps1'),(Join-Path $PSScriptRoot 'LICENSES.txt') $stage
$files=@(Get-ChildItem (Join-Path $stage 'Driver'),(Join-Path $stage 'Broker'),(Join-Path $stage 'Tgpio') -File -Recurse|ForEach-Object {[ordered]@{Path=$_.FullName.Substring($stage.Length+1);SHA256=(Get-FileHash $_.FullName).Hash}})
[ordered]@{Version='1.56.0.0';DriverVersion='1.52.0.0';TgpioVersion='18.0.0.4';Qualification=[bool]$QualificationBuild;Files=$files}|ConvertTo-Json -Depth 5|Set-Content (Join-Path $stage 'payload.json') -Encoding UTF8
$zip=Join-Path $PSScriptRoot 'HardwareSetup.payload.zip'
if(Test-Path $zip){Remove-Item $zip}
Compress-Archive -Path (Join-Path $stage '*') -DestinationPath $zip
$compiler=Join-Path $env:SystemRoot 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
$unsigned=Join-Path $PSScriptRoot 'TimeCardHardwareSetup.unsigned.exe'
$compilerOptions = @()
if ($QualificationBuild) { $compilerOptions += '/define:QUALIFICATION' }
& $compiler @compilerOptions /nologo /target:winexe /platform:x64 /optimize+ /warnaserror+ "/out:$unsigned" "/win32manifest:$PSScriptRoot\Source\app.manifest" "/win32icon:$PSScriptRoot\Source\timecard-app.ico" "/resource:$zip,TimeCardHardwareSetup.Payload" /reference:System.dll /reference:System.Core.dll /reference:System.Management.dll /reference:System.Drawing.dll /reference:System.Windows.Forms.dll /reference:System.IO.Compression.dll /reference:System.IO.Compression.FileSystem.dll (Join-Path $PSScriptRoot 'Source\Program.cs') (Join-Path $PSScriptRoot 'Source\HardwarePlan.cs')
if($LASTEXITCODE -ne 0){throw 'Hardware setup compilation failed'}
$setup=Join-Path $PSScriptRoot 'TimeCardHardwareSetup-1.56.0-x64.exe'
if ($QualificationBuild) {
    Copy-Item $unsigned (Join-Path $PSScriptRoot 'TimeCardHardwareSetup-1.56.0-x64-qualification.exe') -Force
    Write-Output 'Unsigned qualification build only. Do not sign or distribute.'
    return
}
Copy-Item $unsigned $setup -Force
Sign-Code $setup
[ordered]@{Created=(Get-Date -Format o);QualifiedBrokerSHA256=$expected.UnsignedBrokerSHA256;SignedBrokerSHA256=(Get-FileHash $broker).Hash;UnsignedSetupSHA256=(Get-FileHash $unsigned).Hash;UnsignedSetupPayloadSHA256=(Get-NormalizedPeHash $unsigned);SetupSHA256=(Get-FileHash $setup).Hash;DriverVersion='1.52.0.0';BrokerVersion=(Get-Item -LiteralPath $broker).VersionInfo.FileVersion;ProductionBootstrap=$true;InstallerStillNeedsSigning=(!$CertificateThumbprint)}|ConvertTo-Json|Set-Content (Join-Path $PSScriptRoot 'signing-result.json') -Encoding UTF8
if($CertificateThumbprint){& (Join-Path $PSScriptRoot 'Verify-ReturnedPackage.ps1')}
else{Write-Output 'Production installer built with the signed broker. Sign TimeCardHardwareSetup-1.56.0-x64.exe, then run Verify-ReturnedPackage.ps1.'}
