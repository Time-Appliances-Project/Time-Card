$ErrorActionPreference='Stop'
$root=Split-Path $PSScriptRoot -Parent
$msbuild=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs=& $msbuild -latest -products '*' -requires Microsoft.Component.MSBuild -property installationPath
if(!$vs){throw 'Visual Studio MSBuild is required'}
$build=Join-Path $vs 'MSBuild/Current/Bin/MSBuild.exe'
& $build "$root/TimeCardTgpio.Tests/TimeCardTgpio.Tests.csproj" /p:Configuration=Release /nologo /verbosity:minimal
if($LASTEXITCODE){throw 'TGPIO test build failed'}
& "$root/TimeCardTgpio.Tests/bin/Release/TimeCardTgpio.Tests.exe"
if($LASTEXITCODE){throw 'TGPIO tests failed'}
