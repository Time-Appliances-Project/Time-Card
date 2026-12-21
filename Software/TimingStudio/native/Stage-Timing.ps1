
param(
    [Parameter(Mandatory=$true)][string]$Stage,
    [Parameter(Mandatory=$true)][string]$WebViewPackage,
    [Parameter(Mandatory=$true)][string]$PythonPackage,
    [Parameter(Mandatory=$true)][string]$WheelDirectory,
    [switch]$PublicBuild
)
$ErrorActionPreference='Stop'
$root=Split-Path -Parent $PSScriptRoot
if(Test-Path $Stage){throw "Choose a new staging folder to avoid stale binaries."}
$engine=Join-Path $Stage 'Timing'
New-Item -ItemType Directory -Force $engine | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path $PythonPackage).Path,$engine)
$runtime=[System.IO.Compression.ZipFile]::OpenRead((Resolve-Path $WebViewPackage).Path)
try {
 foreach($name in 'lib/net462/Microsoft.Web.WebView2.Core.dll','lib/net462/Microsoft.Web.WebView2.Wpf.dll','runtimes/win-x64/native/WebView2Loader.dll','LICENSE.txt','NOTICE.txt'){
   $entry=$runtime.GetEntry($name)
   if ($null -eq $entry){throw "WebView2 package missing $name"}
   $target=$entry.Name
   if($name.EndsWith('.txt')){$target='WebView2-'+$target}
   [System.IO.Compression.ZipFileExtensions]::ExtractToFile($entry,(Join-Path $Stage $target))
 }
} finally {$runtime.Dispose()}
foreach($name in 'engine.py','studio.py','ssh_channel.py','simulation.py','observer.py','analysis_tools.py','web'){
  Copy-Item (Join-Path $root $name) $engine -Recurse -Exclude '*.pyc','__pycache__'
}


if (-not $PublicBuild) {
    Copy-Item (Join-Path $root 'vendor') $engine -Recurse -Exclude '*.pyc','__pycache__'
}
$libs=Join-Path $engine 'ssh_lib'
New-Item -ItemType Directory -Force $libs | Out-Null
Get-Content (Join-Path $PSScriptRoot 'windows-ssh.sha256') | ForEach-Object {
    $digest,$name = $_ -split '  ',2
    $file = Join-Path $WheelDirectory $name
    if ((Get-FileHash $file -Algorithm SHA256).Hash -ne $digest) {throw "Unexpected wheel digest for $name"}
    [System.IO.Compression.ZipFile]::ExtractToDirectory((Resolve-Path $file).Path,$libs)
}
