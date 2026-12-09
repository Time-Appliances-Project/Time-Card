#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$broker = Join-Path $root 'TimeCardBroker\bin\Release\TimeCardBroker.exe'
$tests = Join-Path $root 'TimeCardBroker.Tests\bin\Release\TimeCardBroker.Tests.exe'
$name = 'TimeCardHardwareBroker'
if (Get-Service $name -ErrorAction SilentlyContinue) { throw 'Broker tests require an isolated machine without the production service.' }
$user = 'TCBrokerTest' + (Get-Random -Maximum 999999)
$password = [guid]::NewGuid().ToString('N') + '!Aa9'
try {
    & sc.exe create $name binPath= ('"' + $broker + '"') start= demand obj= LocalSystem
    if ($LASTEXITCODE -ne 0) { throw 'Test service creation failed' }
    Start-Service $name
    & $tests
    if ($LASTEXITCODE -ne 0) { throw 'Broker protocol tests failed' }
    New-LocalUser -Name $user -Password (ConvertTo-SecureString $password -AsPlainText -Force) -AccountNeverExpires | Out-Null
    & $tests $user $password
    if ($LASTEXITCODE -ne 0) { throw 'Broker standard-user tests failed' }
} finally {
    Stop-Service $name -ErrorAction SilentlyContinue
    & sc.exe delete $name
    Remove-LocalUser $user -ErrorAction SilentlyContinue
}
