#Requires -Version 5.1
[CmdletBinding()]
param([Parameter(Mandatory=$true)][string]$OutputDirectory,[Parameter(Mandatory=$true)][string]$QualifiedCommit,[Parameter(Mandatory=$true)][string]$QualificationRun)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
$OutputDirectory=[IO.Path]::GetFullPath($OutputDirectory).TrimEnd('\')
if(Test-Path $OutputDirectory){throw 'Signing handoff output already exists'}
$null=New-Item -ItemType Directory -Path $OutputDirectory,(Join-Path $OutputDirectory 'Source'),(Join-Path $OutputDirectory 'Driver') -Force
$broker=Join-Path $root 'TimeCardBroker\bin\Release\TimeCardBroker.exe'
Copy-Item $broker (Join-Path $OutputDirectory 'TimeCardBroker.unsigned.exe')
Copy-Item (Join-Path $root 'HardwareSigning\*') $OutputDirectory
Copy-Item (Join-Path $root 'signed\1.52.0.0\*') (Join-Path $OutputDirectory 'Driver')
Copy-Item (Join-Path $root 'signed\TGPIO-18.0.0.4') (Join-Path $OutputDirectory 'Tgpio') -Recurse
Copy-Item (Join-Path $root 'signed\TGPIO-18.0.0.4.sha256.json') (Join-Path $OutputDirectory 'tgpio-hashes.json')
Copy-Item (Join-Path $root 'signed\1.52.0.0.sha256.json') (Join-Path $OutputDirectory 'driver-hashes.json')
Copy-Item (Join-Path $root 'install-hardware-broker.ps1'),(Join-Path $root 'TimeCardHardwareSetup\LICENSES.txt') $OutputDirectory
Copy-Item (Join-Path $root 'TimeCardHardwareSetup\Program.cs'),(Join-Path $root 'TimeCardHardwareSetup\HardwarePlan.cs'),(Join-Path $root 'TimeCardHardwareSetup\app.manifest'),(Join-Path $root 'assets\timecard-app.ico') (Join-Path $OutputDirectory 'Source')
[ordered]@{Prepared=(Get-Date -Format o);Commit=$QualifiedCommit;QualificationRun=$QualificationRun;Version='1.56.0.0';UnsignedBrokerSHA256=(Get-FileHash $broker).Hash;DriverVersion='1.52.0.0';StoreDriverIncluded=$false;StoreElevationCapability=$false}|ConvertTo-Json|Set-Content (Join-Path $OutputDirectory 'qualification.json') -Encoding UTF8
Get-ChildItem $OutputDirectory -Recurse -File|ForEach-Object { (Get-FileHash $_.FullName).Hash.ToLowerInvariant()+'  '+$_.FullName.Substring(([IO.Path]::GetFullPath($OutputDirectory)).Length+1).Replace('\','/') }|Set-Content (Join-Path $OutputDirectory 'SHA256SUMS.txt') -Encoding ASCII
Write-Output "Signing handoff prepared: $OutputDirectory"
