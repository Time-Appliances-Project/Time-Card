# Copyright (c) 2026 Ahmad Byagowi. See ../LICENSE.
[CmdletBinding(SupportsShouldProcess=$true)]
param(
    [Parameter(Mandatory=$true)][ValidateSet('W890','Z890','FE00Dual','FE00Single')][string]$Profile,
    [string]$PackagePath='',
    [switch]$ValidateOnly
)
Set-StrictMode -Version Latest
$ErrorActionPreference='Stop'
$ProgressPreference='SilentlyContinue'
if(!$PackagePath){$PackagePath=Join-Path $PSScriptRoot 'releases/18.0.0.4'}
$package=(Resolve-Path $PackagePath).Path
$release=Get-Content (Join-Path $package 'RELEASE.json') -Raw | ConvertFrom-Json
if($release.driverVersion -ne '18.0.0.4'){throw 'This installer expects version 18.0.0.4'}
foreach($file in $release.files.PSObject.Properties){
    if((Get-FileHash (Join-Path $package $file.Name) -Algorithm SHA256).Hash -ne $file.Value){throw "Package checksum failed: $($file.Name)"}
}
$sig=Get-AuthenticodeSignature (Join-Path $package 'Driver/tgpio.cat')
if($sig.Status -ne 'Valid' -or $sig.SignerCertificate.Subject -notmatch '^CN=Microsoft Windows Hardware Compatibility Publisher,'){
    throw 'A valid Microsoft Windows Hardware Compatibility Publisher catalog is required'
}
$baseboards=@(Get-CimInstance Win32_BaseBoard)
if($baseboards.Count -ne 1){throw 'Expected one motherboard. Cannot select a TGPIO profile.'}
$board=([string]$baseboards[0].Product).Trim()
# A shared chipset name alone is insufficient to select MMIO addresses.
$boards=@{
    FE00Dual=@('SP2C741D16-2T','W790D8UD-1L1N2T/BCM')
    FE00Single=@(
        'Pro WS W790E-SAGE SE',
        'ROG MAXIMUS Z790 EXTREME',
        'ROG STRIX Z690-I GAMING WIFI',
        'ROG STRIX Z790-G GAMING WIFI',
        'ROG MAXIMUS Z690 EXTREME',
        'Pro WS W790-ACE',
        'ROG STRIX Z790-I GAMING WIFI')
    W890=@('Pro WS W890E-SAGE SE')
    Z890=@('ROG MAXIMUS Z890 EXTREME','ProArt Z890-CREATOR WIFI')
}
if($board -notin $boards[$Profile]){throw "Motherboard '$board' does not match the $Profile profile. Expected $($boards[$Profile] -join ' or ')."}
$addresses=switch($Profile){
    'W890' {0xF6801210; 0xF6801310}
    'FE00Single' {0xFE001210; 0}
    'Z890' {0xFE001210; 0xFE001310}
    'FE00Dual' {0xFE001210; 0xFE001310}
    default {throw 'Unknown TGPIO profile'}
}
$useSecond=[int]($addresses[1] -ne 0)
if($ValidateOnly){
    [pscustomobject]@{
        Version=$release.driverVersion; Profile=$Profile; Board=$board
        BlockCount=1+$useSecond
        Block0=('0x{0:X8}' -f $addresses[0])
        Block1=if($useSecond){'0x{0:X8}' -f $addresses[1]}else{$null}
        Catalog=$sig.Status; Signer=$sig.SignerCertificate.Subject; Package=$package
    }
    return
}
$admin=([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if(!$admin -or ![Environment]::Is64BitProcess){throw 'Run an x64 PowerShell as Administrator'}
$devices=@(Get-CimInstance Win32_PnPEntity | Where-Object {$_.HardwareID -contains 'ROOT\TGPIO'})
if($devices.Count -gt 1){throw 'Multiple ROOT\TGPIO instances exist; remove the duplicate before installing'}
$expectedSys=$release.files.'Driver/tgpio.sys'
$service=Get-CimInstance Win32_SystemDriver -Filter "Name='tgpio'"
if($devices.Count -eq 1 -and $service){
    $current=@(Get-CimInstance Win32_PnPSignedDriver | Where-Object DeviceID -eq $devices[0].DeviceID)
    $currentImage=$service.PathName -replace '^\\\?\?\\',''
    if($current.Count -eq 1 -and $current[0].DriverVersion -eq '18.0.0.4' -and (Get-FileHash $currentImage).Hash -ne $expectedSys){
        throw 'A different 18.0.0.4 package is installed. Export and uninstall that TGPIO test package first; see README.md. Windows can deduplicate identical INFs and retain the old test-signed binary.'
    }
}
if(!$PSCmdlet.ShouldProcess("$board ($Profile)",'Install the Microsoft-signed TGPIO driver and configure its board addresses')){return}
$id=$null
try {
    if($devices.Count -eq 1){$id=$devices[0].DeviceID}else{
        if(-not ('TgpioRootDevice' -as [type])){Add-Type -Path (Join-Path $PSScriptRoot 'tools/RootDevice.cs')}
        if([TgpioRootDevice]::Sizes() -ne '32,584'){throw 'Unexpected x64 SetupAPI structure sizes'}
        $id=[TgpioRootDevice]::Create((Join-Path $package 'Driver/tgpio.inf'))
    }
    Disable-PnpDevice -InstanceId $id -Confirm:$false
    if((Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_ProblemCode).Data -ne 22){throw 'The device must be disabled before binding the package'}
    & pnputil.exe /add-driver (Join-Path $package 'Driver/tgpio.inf') /install
    # 259 is the no-change result for an already current package. The binary
    # and disabled-device checks below still must pass before activation.
    if($LASTEXITCODE -notin 0,259,3010){throw "PnP package installation failed: $LASTEXITCODE"}
    $service=Get-CimInstance Win32_SystemDriver -Filter "Name='tgpio'"
    if(!$service -or $service.State -eq 'Running'){throw 'The installed service must remain stopped while configuring the board profile'}
    $image=$service.PathName -replace '^\\\?\?\\',''
    if((Get-FileHash $image).Hash -ne $expectedSys){throw 'Windows selected a different binary. The device remains disabled; inspect the existing TGPIO package.'}
    if((Get-PnpDeviceProperty -InstanceId $id -KeyName DEVPKEY_Device_ProblemCode).Data -ne 22){throw 'The device did not remain disabled during installation'}
    $key='HKLM:/SYSTEM/CurrentControlSet/Services/tgpio/Parameters'
    foreach($pair in @(@('Addr0Low',$addresses[0]),@('Addr0High',0),@('Addr1Low',$addresses[1]),@('Addr1High',0),@('MmioSize',0x38),@('UseSecond',$useSecond))){
        $null=New-ItemProperty -Path $key -Name $pair[0] -Value $pair[1] -PropertyType DWord -Force
    }
    $readback=Get-ItemProperty $key
    if($readback.UseSecond -ne $useSecond -or $readback.MmioSize -ne 0x38){throw 'Board configuration readback failed'}
    foreach($i in 0,1){
        if(($readback."Addr${i}Low" -band 0xFFFFFFFFL) -ne ($addresses[$i] -band 0xFFFFFFFFL) -or $readback."Addr${i}High" -ne 0){throw 'Board address readback failed'}
    }
    Enable-PnpDevice -InstanceId $id -Confirm:$false
    $device=Get-PnpDevice -InstanceId $id
    $service=Get-CimInstance Win32_SystemDriver -Filter "Name='tgpio'"
    if($device.Status -ne 'OK' -or $service.State -ne 'Running'){throw 'The driver did not start successfully'}
    $ctl=Join-Path $package 'Tools/tgpioctl.exe'
    & $ctl info
    if($LASTEXITCODE){throw 'Driver information query failed'}
    foreach($i in 0..$useSecond){& $ctl status $i;if($LASTEXITCODE){throw "Block $i status query failed"}}
    Write-Output "Installed TGPIO-TSync 18.0.0.4 on $board, instance $id, profile $Profile."
    if((Get-CimInstance Win32_ComputerSystem).HypervisorPresent){
        Write-Warning 'The Windows hypervisor is running. Installation and read-only checks succeeded; precision ART/TSC timing requires a bare-metal boot.'
    }
} catch {
    if($id){Disable-PnpDevice -InstanceId $id -Confirm:$false -ErrorAction SilentlyContinue}
    throw
}
