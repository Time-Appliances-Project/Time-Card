param([Parameter(Mandatory=$true)][string]$Destination)
$ErrorActionPreference='Stop'
Push-Location $PSScriptRoot
try {
    if (!(Get-Command cl.exe -ErrorAction SilentlyContinue)) {
        $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
        $vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
        if (!$vs) { throw 'Visual Studio x64 C++ tools are required for Time Stick.' }
        Import-Module "$vs\Common7\Tools\Microsoft.VisualStudio.DevShell.dll"
        Enter-VsDevShell -VsInstallPath $vs -SkipAutomaticLocation -DevCmdArguments '-arch=x64 -host_arch=x64'
    }
    if (!(Test-Path 'node_modules\.bin\esbuild.cmd')) {
        npm.cmd ci --ignore-scripts --no-audit --no-fund
        if ($LASTEXITCODE) {throw 'Unable to install the Time Stick UI dependencies'}
    }
    npm.cmd run build
    if ($LASTEXITCODE) {throw 'Time Stick UI build failed'}
    cargo build --locked --release --features custom-protocol --manifest-path apps/windows/src-tauri/Cargo.toml --target-dir .build/windows
    if ($LASTEXITCODE) {throw 'Time Stick backend build failed'}
    & .\apps\windows\scripts\build-factory.ps1
    & cl.exe /nologo /std:c++17 /EHsc /O2 /MT /D_WIN32_WINNT=0x0A00 /DWIN32_LEAN_AND_MEAN /DNOMINMAX /Fo.build\windows\peer.obj /Fe.build\windows\TimeStick-Ethernet-Peer.exe apps\windows\bench\ptp-peer.cpp ws2_32.lib iphlpapi.lib
    if ($LASTEXITCODE) {throw 'Ethernet test peer build failed'}
    New-Item -ItemType Directory -Path $Destination -Force | Out-Null
    Copy-Item .build\windows\release\timecard-stick.exe,.build\windows\TimeStick-Ethernet-Peer.exe,apps\windows\bench\TimeStick-Factory.exe,dist\licenses.txt,NOTICE.md -Destination $Destination -Force
} finally {
    Pop-Location
}
