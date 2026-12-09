#Requires -RunAsAdministrator
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$bundle=Join-Path $root 'out\ExternalSigningTest'
& (Join-Path $PSScriptRoot 'prepare-hardware-signing.ps1') -OutputDirectory $bundle -QualifiedCommit 'test-build' -QualificationRun 'isolated-signing-test'
$certificate=$null
try{
 $certificate=New-SelfSignedCertificate -Type Custom -Subject 'CN=Time Card isolated signing test' -KeyUsage DigitalSignature -CertStoreLocation 'Cert:\LocalMachine\My' -KeyExportPolicy NonExportable -TextExtension @('2.5.29.37={text}1.3.6.1.5.5.7.3.3','2.5.29.19={text}') -KeyAlgorithm RSA -KeyLength 2048 -HashAlgorithm SHA256 -NotAfter (Get-Date).AddHours(2)
 $cer=Join-Path $bundle 'test.cer'
 $null=Export-Certificate -Cert $certificate -FilePath $cer
 $null=Import-Certificate -FilePath $cer -CertStoreLocation 'Cert:\LocalMachine\TrustedPeople'
 $sign=Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\signtool.exe"|Sort-Object FullName -Descending|Select-Object -First 1 -ExpandProperty FullName
 Copy-Item (Join-Path $bundle 'TimeCardBroker.unsigned.exe') (Join-Path $bundle 'TimeCardBroker.exe')
 & $sign sign /sha1 $certificate.Thumbprint /sm /fd SHA256 (Join-Path $bundle 'TimeCardBroker.exe')
 if($LASTEXITCODE -ne 0){throw 'Test broker signature failed'}
 & (Join-Path $bundle 'Complete-Signing.ps1')
 & $sign sign /sha1 $certificate.Thumbprint /sm /fd SHA256 (Join-Path $bundle 'TimeCardHardwareSetup-1.55.0-x64.exe')
 if($LASTEXITCODE -ne 0){throw 'Test installer signature failed'}
 & (Join-Path $bundle 'Verify-ReturnedPackage.ps1') -AllowUntimestampedTest
 . (Join-Path $bundle 'SigningCommon.ps1')
 $copy=Join-Path $bundle 'tampered.exe'
 Copy-Item (Join-Path $bundle 'TimeCardBroker.unsigned.exe') $copy
 $bytes=[IO.File]::ReadAllBytes($copy);$bytes[1024]=$bytes[1024] -bxor 1;[IO.File]::WriteAllBytes($copy,$bytes)
 $rejected=$false
 try{Assert-SameExecutable (Join-Path $bundle 'TimeCardBroker.unsigned.exe') $copy}catch{$rejected=$true}
 if(!$rejected){throw 'Altered broker payload accepted'}
 Write-Output 'PASS: external broker signing, production bootstrap rebuild, final installer signing, embedded payload validation and tamper rejection'
}finally{
 if($certificate){
  Remove-Item ('Cert:\LocalMachine\TrustedPeople\'+$certificate.Thumbprint) -ErrorAction SilentlyContinue
  Remove-Item ('Cert:\LocalMachine\My\'+$certificate.Thumbprint) -DeleteKey -ErrorAction SilentlyContinue
 }
}
