#Requires -Version 5.1
[CmdletBinding()]
param([switch]$ForSigning)
. "$PSScriptRoot\Checks.ps1"
$root = Split-Path -Parent $PSScriptRoot
if ($ForSigning) { $null = Get-PublisherPin }
$dest = "$root\out\broker-input"
$null = New-Item -ItemType Directory -Path $dest
Copy-Item -LiteralPath "$root\TimeCardBroker\bin\Release\TimeCardBroker.exe" -Destination $dest
Assert-BrokerArtifact $dest
Get-FileHash "$dest\TimeCardBroker.exe" | Format-List Hash,Path
