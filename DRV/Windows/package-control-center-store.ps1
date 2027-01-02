#Requires -Version 5.1
[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidatePattern('^[A-Za-z0-9.-]{3,50}$')][string]$IdentityName,
    [Parameter(Mandatory)][string]$Publisher,
    [Parameter(Mandatory)][string]$PublisherDisplayName,
    [string]$MakeAppx,
    [switch]$SkipBuild,
    [switch]$PackagedBroker,
    [switch]$QualificationPackage
)
$ErrorActionPreference='Stop'
if(-not $Publisher.StartsWith('CN=',[StringComparison]::OrdinalIgnoreCase)){throw 'Use the exact Publisher distinguished name from Partner Center.'}
if(-not $SkipBuild){
    & (Join-Path $PSScriptRoot 'build-gui.cmd') release
    if($LASTEXITCODE -ne 0){throw 'Time Card Studio build failed'}
}
if(-not $MakeAppx){
    $MakeAppx=Get-ChildItem "${env:ProgramFiles(x86)}\Windows Kits\10\bin\*\x64\makeappx.exe" -ErrorAction SilentlyContinue|Sort-Object FullName -Descending|Select-Object -First 1 -ExpandProperty FullName
}
if(-not $MakeAppx -or -not (Test-Path -LiteralPath $MakeAppx)){throw 'Windows SDK x64 MakeAppx.exe is required'}
$release=Join-Path $PSScriptRoot 'TimeCardControlCenter\bin\Release'
$guide='QuickStart.txt'
if($PackagedBroker){
    # Separate both outputs and intermediates from the ordinary Store and offline builds.
    $vswhere=Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $build=& $vswhere -latest -products '*' -requires Microsoft.Component.MSBuild -find 'MSBuild\**\Bin\amd64\MSBuild.exe' | Select-Object -First 1
    if(!$build){throw 'Visual Studio MSBuild is required for the packaged broker'}
    foreach($name in 'TimeCardControlCenter','TimeCardBroker'){
        & $build "$PSScriptRoot\$name\$name.csproj" /t:Rebuild /p:Configuration=Release /p:Platform=AnyCPU /p:BundleHardwareSetup=false /p:DefineConstants=PACKAGED_BROKER /p:OutputPath=bin\PackagedBroker\ /p:IntermediateOutputPath=obj\PackagedBroker\ /nologo /v:minimal
        if($LASTEXITCODE){throw "Packaged service build failed for $name"}
    }
    $release=Join-Path $PSScriptRoot 'TimeCardControlCenter\bin\PackagedBroker'
    $guide='PackagedBrokerQuickStart.txt'
}
$exe=Join-Path $release 'TimeCardControlCenter.exe'
$app = [Reflection.Assembly]::ReflectionOnlyLoad([IO.File]::ReadAllBytes($exe))
if ($app.GetType('TimeCardControlCenter.PortableHardwareSetup', $false)) {
    throw 'The offline installer launcher cannot be included in a Store build.'
}
$protocol=$app.GetType('TimeCardControlCenter.BrokerProtocol',$true)
$compiledService=$protocol.GetField('ServiceName',[Reflection.BindingFlags]'NonPublic,Static').GetRawConstantValue()
$expectedService=if($PackagedBroker){'TimeCardStudioHardwareBroker'}else{'TimeCardHardwareBroker'}
if($compiledService -ne $expectedService){throw 'Studio was compiled for a different hardware broker'}
$version=[Version](Get-Item $exe).VersionInfo.FileVersion
if($version.Revision -ne 0){throw 'Microsoft Store requires the final package version component to be zero'}
$tag=$version.ToString()
$suffix=if($QualificationPackage){'-qualification-unsigned'}else{'-store-unsigned'}
if($PackagedBroker){$suffix='-broker'+$suffix}
$out=Join-Path $PSScriptRoot 'out'
$null=New-Item -ItemType Directory -Path $out -Force
$stage=Join-Path $out ('msix-stage-'+[guid]::NewGuid().ToString('N'))
$null=New-Item -ItemType Directory -Path (Join-Path $stage 'Assets') -Force
Copy-Item (Join-Path $release 'TimeStick') $stage -Recurse
Copy-Item $exe,($exe+'.config'),(Join-Path $release 'THIRD_PARTY_NOTICES.md'),(Join-Path $release 'MINICOD-LICENSE.txt') $stage
if ($app.GetReferencedAssemblies().Name -contains 'Microsoft.Web.WebView2.Wpf') {
    $timing = Join-Path $release 'Timing'
    if (Test-Path (Join-Path $timing 'vendor')) { throw 'Store builds must omit private evaluation modules.' }
    foreach ($item in 'python.exe','studio.py','engine.py','web\index.html') {
        if (-not (Test-Path (Join-Path $timing $item))) { throw "Missing timing runtime file $item" }
    }
    Copy-Item $timing $stage -Recurse -Exclude '*.pyc','__pycache__'
    foreach ($item in 'Microsoft.Web.WebView2.Core.dll','Microsoft.Web.WebView2.Wpf.dll','WebView2Loader.dll','WebView2-LICENSE.txt','WebView2-NOTICE.txt') {
        Copy-Item (Join-Path $release $item) $stage
    }
}
Copy-Item (Join-Path $PSScriptRoot '..\..\LICENSE.md') $stage
Copy-Item (Join-Path $PSScriptRoot "TimeCardControlCenter\Store\$guide") (Join-Path $stage 'QuickStart.txt')
if($PackagedBroker){
    $brokerDir=New-Item -ItemType Directory -Path (Join-Path $stage 'Broker')
    Copy-Item (Join-Path $PSScriptRoot 'TimeCardBroker\bin\PackagedBroker\TimeCardBroker.exe') $brokerDir.FullName
}
Copy-Item (Join-Path $PSScriptRoot 'TimeCardControlCenter\Store\PrivacyPolicy.txt') $stage
$remoteBridge=Join-Path $PSScriptRoot 'TimeCardRemoteBridge\bin\Release\TimeCardRemoteBridge.exe'
if(-not (Test-Path -LiteralPath $remoteBridge)){throw 'Build the remote hardware helper before packaging'}
$null=New-Item -ItemType Directory -Path (Join-Path $stage 'RemoteBridge')
Copy-Item $remoteBridge (Join-Path $stage 'RemoteBridge\TimeCardRemoteBridge.exe')
Add-Type -AssemblyName System.Drawing
$source=[Drawing.Image]::FromFile((Join-Path $PSScriptRoot 'assets\timecard-app-icon.png'))
try{
    foreach($size in @(44,50,150)){
        $bitmap=New-Object Drawing.Bitmap $size,$size
        $graphics=[Drawing.Graphics]::FromImage($bitmap)
        try{
            $graphics.Clear([Drawing.Color]::Transparent)
            $graphics.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $scale=[Math]::Min(($size*0.8)/$source.Width,($size*0.8)/$source.Height)
            $w=[int]($source.Width*$scale);$h=[int]($source.Height*$scale)
            $graphics.DrawImage($source,[int](($size-$w)/2),[int](($size-$h)/2),$w,$h)
            $bitmap.Save((Join-Path $stage "Assets\Logo$size.png"),[Drawing.Imaging.ImageFormat]::Png)
        }finally{$graphics.Dispose();$bitmap.Dispose()}
    }
    # Start uses the tile assets. Provide native pixel sizes for taskbar and app-list icons.
    foreach($size in @(16,20,24,32,40,48,64,96,128,256)){
        $bitmap=New-Object Drawing.Bitmap $size,$size
        $graphics=[Drawing.Graphics]::FromImage($bitmap)
        try{
            $graphics.Clear([Drawing.Color]::Transparent)
            $graphics.InterpolationMode=[Drawing.Drawing2D.InterpolationMode]::HighQualityBicubic
            $graphics.PixelOffsetMode=[Drawing.Drawing2D.PixelOffsetMode]::Half
            $graphics.DrawImage($source,0,0,$size,$size)
            foreach($iconVariant in @('','_altform-unplated')){
                $bitmap.Save((Join-Path $stage "Assets\Logo44.targetsize-$size$iconVariant.png"),[Drawing.Imaging.ImageFormat]::Png)
            }
        }finally{$graphics.Dispose();$bitmap.Dispose()}
    }
}finally{$source.Dispose()}
$identityXml=[Security.SecurityElement]::Escape($IdentityName)
$publisherXml=[Security.SecurityElement]::Escape($Publisher)
$displayXml=[Security.SecurityElement]::Escape($PublisherDisplayName)
$extraNamespaces=$extraIgnorable=$serviceExtension=$serviceCapabilities=''
if($PackagedBroker){
    $extraNamespaces='xmlns:desktop6="http://schemas.microsoft.com/appx/manifest/desktop/windows10/6"'
    $extraIgnorable=' desktop6'
    $serviceCapabilities='<rescap:Capability Name="packagedServices" /><rescap:Capability Name="localSystemServices" />'
    $serviceExtension=@'
        <desktop6:Extension Category="windows.service" Executable="Broker\TimeCardBroker.exe" EntryPoint="Windows.FullTrustApplication">
          <desktop6:Service Name="TimeCardStudioHardwareBroker" StartupType="manual" StartAccount="localSystem">
            <desktop6:TriggerEvents>
              <desktop6:TriggerCustom Action="ActionStart" Subtype="39b8d454-f6bb-4055-a81d-7cec369bd99c">
                <desktop6:LevelData Value="4" />
              </desktop6:TriggerCustom>
            </desktop6:TriggerEvents>
          </desktop6:Service>
        </desktop6:Extension>
'@
}
$manifest=@"
<?xml version="1.0" encoding="utf-8"?>
<Package xmlns="http://schemas.microsoft.com/appx/manifest/foundation/windows10" xmlns:uap="http://schemas.microsoft.com/appx/manifest/uap/windows10" xmlns:rescap="http://schemas.microsoft.com/appx/manifest/foundation/windows10/restrictedcapabilities" xmlns:uap3="http://schemas.microsoft.com/appx/manifest/uap/windows10/3" xmlns:uap5="http://schemas.microsoft.com/appx/manifest/uap/windows10/5" xmlns:desktop="http://schemas.microsoft.com/appx/manifest/desktop/windows10" xmlns:desktop4="http://schemas.microsoft.com/appx/manifest/desktop/windows10/4" $extraNamespaces IgnorableNamespaces="uap uap3 uap5 desktop desktop4 rescap$extraIgnorable">
  <Identity Name="$identityXml" Publisher="$publisherXml" Version="$tag" ProcessorArchitecture="x64" />
  <Properties><DisplayName>Time Card Studio</DisplayName><PublisherDisplayName>$displayXml</PublisherDisplayName><Description>Time Card and TGPIO timing, measurement and diagnostics</Description><Logo>Assets\Logo50.png</Logo></Properties>
  <Dependencies><TargetDeviceFamily Name="Windows.Desktop" MinVersion="10.0.19041.0" MaxVersionTested="10.0.26200.0" /></Dependencies>
  <Resources><Resource Language="en-us" /></Resources>
  <Applications>
    <Application Id="ControlCenter" Executable="TimeCardControlCenter.exe" EntryPoint="Windows.FullTrustApplication" desktop4:Subsystem="windows" desktop4:SupportsMultipleInstances="true">
      <uap:VisualElements DisplayName="Time Card Studio" Description="Time Card and TGPIO timing, measurement and diagnostics" BackgroundColor="#081725" Square150x150Logo="Assets\Logo150.png" Square44x44Logo="Assets\Logo44.png" />
      <Extensions>
        <uap5:Extension Category="windows.appExecutionAlias" Executable="RemoteBridge\TimeCardRemoteBridge.exe" EntryPoint="Windows.FullTrustApplication">
          <uap5:AppExecutionAlias desktop4:Subsystem="console"><uap5:ExecutionAlias Alias="TimeCardRemoteBridge.exe" /></uap5:AppExecutionAlias>
        </uap5:Extension>
$serviceExtension
      </Extensions>
    </Application>
  </Applications>
  <Capabilities><rescap:Capability Name="runFullTrust" />$serviceCapabilities</Capabilities>
</Package>
"@
$manifest|Set-Content -LiteralPath (Join-Path $stage 'AppxManifest.xml') -Encoding UTF8
$package=Join-Path $out "TimeCardStudio-$tag-x64$suffix.msix"
if(Test-Path $package){throw 'Package already exists; use a new version or review the existing output'}
& $MakeAppx pack /d $stage /p $package /o
if($LASTEXITCODE -ne 0){throw 'MSIX schema or package validation failed'}
[ordered]@{Package=$package;SHA256=(Get-FileHash $package).Hash;IdentityName=$IdentityName;Publisher=$Publisher;Version=$tag;Unsigned=$true;QualificationOnly=[bool]$QualificationPackage;StoreElevationApprovalRequired=$false;PackagedBroker=[bool]$PackagedBroker;ServiceApprovalRequired=[bool]$PackagedBroker;HardwareSetupRequired=$true;DriverIncluded=$false;Manifest=(Join-Path $stage 'AppxManifest.xml')}|ConvertTo-Json|Set-Content ($package+'.json') -Encoding UTF8
Write-Output "Validated unsigned MSIX: $package"
