#Requires -Version 5.1
[CmdletBinding()]
param([switch]$AllowUntimestampedTest)
. (Join-Path $PSScriptRoot 'SigningCommon.ps1')
$broker=Join-Path $PSScriptRoot 'TimeCardBroker.exe'
$setup=Join-Path $PSScriptRoot 'TimeCardHardwareSetup-1.55.0-x64.exe'
$brokerSignature=Assert-Authenticode $broker
$setupSignature=Assert-Authenticode $setup
if(-not $AllowUntimestampedTest -and (!$brokerSignature.TimeStamperCertificate -or !$setupSignature.TimeStamperCertificate)){
 throw 'Production broker and installer signatures must include a trusted timestamp'
}
Assert-SameExecutable (Join-Path $PSScriptRoot 'TimeCardBroker.unsigned.exe') $broker
Assert-SameExecutable (Join-Path $PSScriptRoot 'TimeCardHardwareSetup.unsigned.exe') $setup
$result=Get-Content (Join-Path $PSScriptRoot 'signing-result.json') -Raw|ConvertFrom-Json
if((Get-FileHash $broker).Hash -ne $result.SignedBrokerSHA256){throw 'Broker signature changed after embedding; rebuild the installer'}
Add-Type -AssemblyName System.IO.Compression
$assembly=[Reflection.Assembly]::Load([IO.File]::ReadAllBytes($setup))
$resource=$assembly.GetManifestResourceStream('TimeCardHardwareSetup.Payload')
$archive=New-Object IO.Compression.ZipArchive($resource,[IO.Compression.ZipArchiveMode]::Read)
try{
 $entry=$archive.GetEntry('payload.json')
 $reader=New-Object IO.StreamReader($entry.Open())
 try{$manifest=$reader.ReadToEnd()|ConvertFrom-Json}finally{$reader.Dispose()}
 if($manifest.Qualification){throw 'Qualification payload cannot be distributed'}
 $expectedDriver=Get-Content (Join-Path $PSScriptRoot 'driver-hashes.json') -Raw|ConvertFrom-Json
 foreach($expected in $expectedDriver.Files){
  $members=@($manifest.Files|Where-Object {$_.Path -eq ('Driver\'+$expected.Path)})
  if($members.Count -ne 1 -or $members[0].SHA256 -ne $expected.SHA256){throw 'Embedded driver differs from the Microsoft-signed baseline'}
 }
 $expectedTgpio=Get-Content (Join-Path $PSScriptRoot 'tgpio-hashes.json') -Raw|ConvertFrom-Json
 foreach($expected in $expectedTgpio.Files){
  $members=@($manifest.Files|Where-Object {$_.Path -eq ('Tgpio\'+$expected.Path)})
  if($members.Count -ne 1 -or $members[0].SHA256 -ne $expected.SHA256){throw 'Embedded TGPIO bundle differs from the qualified baseline'}
 }
 if(@($manifest.Files).Count -ne @($expectedDriver.Files).Count+@($expectedTgpio.Files).Count+1){throw 'Unexpected executable payload components'}
 if(@($archive.Entries|Where-Object {$_.Name}).Count -ne @($manifest.Files).Count+3){throw 'Unexpected files in the installer payload'}
 foreach($file in $manifest.Files){
  $entry=$archive.GetEntry($file.Path.Replace('\','/'))
  if(!$entry){$entry=$archive.GetEntry($file.Path)}
  if(!$entry){throw 'Missing embedded component'}
  $stream=$entry.Open();$sha=[Security.Cryptography.SHA256]::Create()
  try{$hash=[BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-','')}finally{$stream.Dispose();$sha.Dispose()}
  if($hash -ne $file.SHA256){throw 'Embedded component hash mismatch'}
  if($file.Path -eq 'Broker\TimeCardBroker.exe' -and $hash -ne $result.SignedBrokerSHA256){throw 'Embedded broker differs from the signed return file'}
 }
}finally{$archive.Dispose();$resource.Dispose()}
[ordered]@{Verified=(Get-Date -Format o);Passed=$true;BrokerSHA256=(Get-FileHash $broker).Hash;SetupSHA256=(Get-FileHash $setup).Hash;BrokerSigner=$brokerSignature.SignerCertificate.Subject;BrokerCertificate=$brokerSignature.SignerCertificate.Thumbprint;SetupSigner=$setupSignature.SignerCertificate.Subject;SetupCertificate=$setupSignature.SignerCertificate.Thumbprint;DriverUnchanged=$true}|ConvertTo-Json|Set-Content (Join-Path $PSScriptRoot 'verification.json') -Encoding UTF8
Write-Output 'PASS: signed broker, production installer, embedded payload and qualified executable integrity'
