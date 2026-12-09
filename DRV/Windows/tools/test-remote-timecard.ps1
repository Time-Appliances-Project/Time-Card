$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$common = Join-Path $root '..\Remote'
$out = Join-Path $root 'out\TimeCardRemote.Tests.exe'
$null = New-Item -ItemType Directory -Path (Split-Path -Parent $out) -Force
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
& $csc /nologo /target:exe /platform:x64 /warnaserror+ /r:System.Web.Extensions.dll "/out:$out" `
    (Join-Path $common 'RemoteProtocol.cs') (Join-Path $common 'RemoteSSH.cs') `
    (Join-Path $root 'TimeCardRemote.Tests\Program.cs')
if ($LASTEXITCODE) { throw 'Remote protocol test compilation failed' }
& $out
if ($LASTEXITCODE) { throw 'Remote protocol tests failed' }
