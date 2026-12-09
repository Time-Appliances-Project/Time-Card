#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PayloadDirectory,
    [ValidatePattern('^S-1-5-21-[0-9-]+$')][string]$OperatorSid,
    [switch]$Maintenance,
    [switch]$ReadOnly,
    [switch]$TgpioConfiguration,
    [ValidateSet('W890','Z890')][string]$TgpioProfile,
    [switch]$Qualification,
    [switch]$Uninstall
)
Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'
$service = 'TimeCardHardwareBroker'
$programFiles = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
$systemDirectory = [Environment]::GetFolderPath([Environment+SpecialFolder]::System)
$base = Join-Path $programFiles 'Time Card\Hardware Broker'
$policy = 'HKLM:\SOFTWARE\TimeCard\HardwareBroker'
$registration = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\TimeCardHardwareBroker'
function Invoke-SC([string[]]$Arguments) {
    & (Join-Path $systemDirectory 'sc.exe') @Arguments | Write-Output
    if ($LASTEXITCODE -ne 0) { throw "Service configuration failed: $LASTEXITCODE" }
}
function Protect-Directory([string]$Path) {
    $null = New-Item -ItemType Directory -Path $Path -Force
    $acl = New-Object Security.AccessControl.DirectorySecurity
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($entry in @(@('S-1-5-18','FullControl'),@('S-1-5-32-544','FullControl'),@('S-1-5-32-545','ReadAndExecute'))) {
        $sid = New-Object Security.Principal.SecurityIdentifier $entry[0]
        $rule = New-Object Security.AccessControl.FileSystemAccessRule($sid,$entry[1],'ContainerInherit,ObjectInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl -LiteralPath $Path -AclObject $acl
}
if ($Uninstall) {
    if (Get-Service $service -ErrorAction SilentlyContinue) {
        Stop-Service $service -Force
        Invoke-SC -Arguments @('delete',$service)
    }
    Remove-Item $policy,$registration -Recurse -Force -ErrorAction SilentlyContinue
    # The certified driver and other Time Card services remain installed.
    Write-Output 'Hardware broker removed. The Time Card driver and your exported files remain installed.'
    exit 0
}
$payload = [IO.Path]::GetFullPath($PayloadDirectory)
$manifest = Get-Content -LiteralPath (Join-Path $payload 'payload.json') -Raw | ConvertFrom-Json
if ($manifest.Version -ne '1.55.0.0') { throw 'Unsupported hardware setup payload version' }
foreach ($file in $manifest.Files) {
    if ($file.Path -notmatch '^(Driver|Broker)\\[A-Za-z0-9_.-]+$' -and $file.Path -notmatch '^Tgpio\\(?:[A-Za-z0-9_.-]+\\)*[A-Za-z0-9_.-]+$' -or $file.Path.Split('\') -contains '..') { throw 'Unexpected payload path' }
    $path = Join-Path $payload $file.Path
    if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $file.SHA256) { throw "Payload hash mismatch: $($file.Path)" }
}
$catalog = Join-Path $payload 'Driver\timecard.cat'
$signature = Get-AuthenticodeSignature -LiteralPath $catalog
if ($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch 'Microsoft Windows Hardware Compatibility Publisher') {
    throw 'The driver catalog must have a valid Microsoft Windows Hardware Compatibility Publisher signature.'
}
$broker = Join-Path $payload 'Broker\TimeCardBroker.exe'
if (-not $Qualification -and (Get-AuthenticodeSignature -LiteralPath $broker).Status -ne 'Valid') {
    throw 'A production hardware broker must be Authenticode signed. Use a qualification build only in the dedicated lab.'
}
if (-not $Qualification) {
    $operatingSystem = Get-CimInstance Win32_OperatingSystem
    if (-not [Environment]::Is64BitProcess -or $operatingSystem.ProductType -ne 1 -or [int]$operatingSystem.BuildNumber -lt 22000) {
        throw 'Time Card hardware setup requires Windows 11 x64. Demo mode in the Store app can run without this hardware setup.'
    }
}
if ($TgpioProfile) {
    & (Join-Path $payload 'Tgpio\Install-SignedDriver.ps1') -Profile $TgpioProfile -ValidateOnly | Write-Output
}
Protect-Directory $base
$lock = [IO.File]::Open((Join-Path $base 'setup.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
$target = Join-Path $base ([string]$manifest.Version)
$stage = Join-Path $base ('.stage-' + [guid]::NewGuid().ToString('N'))
$backup = Join-Path $base ('.backup-' + [guid]::NewGuid().ToString('N'))
$oldService = Get-CimInstance Win32_Service -Filter "Name='$service'"
$oldPath = if ($oldService) { $oldService.PathName } else { $null }
$wasRunning = $oldService -and $oldService.State -eq 'Running'
$hadPolicy = Test-Path $policy
$hadRegistration = Test-Path $registration
$policyBackup = Join-Path $base ('.policy-' + [guid]::NewGuid().ToString('N') + '.reg')
$registrationBackup = Join-Path $base ('.registration-' + [guid]::NewGuid().ToString('N') + '.reg')
$registrationTouched = $false
$created = $false
$promoted = $false
$policyTouched = $false
try {
    if ($hadPolicy) {
        & (Join-Path $systemDirectory 'reg.exe') export 'HKLM\SOFTWARE\TimeCard\HardwareBroker' $policyBackup /y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Unable to save existing broker permissions' }
    }
    if ($hadRegistration) {
        & (Join-Path $systemDirectory 'reg.exe') export 'HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\TimeCardHardwareBroker' $registrationBackup /y | Out-Null
        if ($LASTEXITCODE -ne 0) { throw 'Unable to save existing setup registration' }
    }
    Protect-Directory $stage
    Copy-Item -LiteralPath $broker,(Join-Path $payload 'LICENSES.txt') -Destination $stage
    if (Test-Path ($broker+'.config')) { Copy-Item -LiteralPath ($broker+'.config') -Destination $stage }
    if ((Get-FileHash (Join-Path $stage 'TimeCardBroker.exe')).Hash -ne (Get-FileHash $broker).Hash) { throw 'Staged broker hash mismatch' }
    if ($oldService) { Stop-Service $service -Force }
    if (Test-Path $target) { Move-Item -LiteralPath $target -Destination $backup }
    Move-Item -LiteralPath $stage -Destination $target
    $promoted = $true
    $image = '"' + (Join-Path $target 'TimeCardBroker.exe') + '"'
    if ($oldService) { Invoke-SC -Arguments @('config',$service,'binPath=',$image,'start=','auto','obj=','LocalSystem') }
    else {
        Invoke-SC -Arguments @('create',$service,'binPath=',$image,'start=','auto','obj=','LocalSystem','DisplayName=','Time Card Hardware Broker')
        $created = $true
    }
    Invoke-SC -Arguments @('sdset',$service,'D:(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;SY)(A;;CCDCLCSWRPWPDTLOCRSDRCWDWO;;;BA)(A;;CCLCLORC;;;AU)')
    Invoke-SC -Arguments @('description',$service,'Local authorized access to Time Card hardware for Time Card Control Center.')
    Invoke-SC -Arguments @('failure',$service,'reset=','86400','actions=','restart/5000/restart/15000/restart/60000')
    # Only SYSTEM and administrators can alter policy; users can inspect their permissions.
    $policyTouched = $true
    if (-not (Test-Path $policy)) { $null = New-Item $policy -Force }
    $acl = New-Object Security.AccessControl.RegistrySecurity
    $acl.SetAccessRuleProtection($true,$false)
    foreach ($entry in @(@('S-1-5-18','FullControl'),@('S-1-5-32-544','FullControl'),@('S-1-5-32-545','ReadKey'))) {
        $sid = New-Object Security.Principal.SecurityIdentifier $entry[0]
        $rule = New-Object Security.AccessControl.RegistryAccessRule($sid,$entry[1],'ContainerInherit','None','Allow')
        $acl.AddAccessRule($rule)
    }
    Set-Acl $policy $acl
    if ($OperatorSid) {
        $role = Join-Path $policy 'Operators'
        if (-not (Test-Path $role)) { $null = New-Item $role -Force }
        if ($ReadOnly) { Remove-ItemProperty $role -Name $OperatorSid -ErrorAction SilentlyContinue }
        else { $null = New-ItemProperty $role -Name $OperatorSid -Value 1 -PropertyType DWord -Force }
        $tgpioRole = Join-Path $policy 'TgpioOperators'
        if ($TgpioConfiguration -and -not $ReadOnly) {
            if (-not (Test-Path $tgpioRole)) { $null = New-Item $tgpioRole -Force }
            $null = New-ItemProperty $tgpioRole -Name $OperatorSid -Value 1 -PropertyType DWord -Force
        } elseif ($ReadOnly -and (Test-Path $tgpioRole)) {
            Remove-ItemProperty $tgpioRole -Name $OperatorSid -ErrorAction SilentlyContinue
        }
        $maintainers = Join-Path $policy 'Maintainers'
        if ($Maintenance -and -not $ReadOnly) {
            if (-not (Test-Path $maintainers)) { $null = New-Item $maintainers -Force }
            $null = New-ItemProperty $maintainers -Name $OperatorSid -Value 1 -PropertyType DWord -Force
        } elseif (Test-Path $maintainers) {
            Remove-ItemProperty $maintainers -Name $OperatorSid -ErrorAction SilentlyContinue
        }
    }
    Start-Service $service
    (Get-Service $service).WaitForStatus('Running',[TimeSpan]::FromSeconds(30))
    # Keep the standalone, signed setup for repair/removal through Installed Apps.
    $setup = Join-Path $payload 'TimeCardHardwareSetup.exe'
    $installedSetup = Join-Path $target 'TimeCardHardwareSetup.exe'
    Copy-Item -LiteralPath $setup -Destination $installedSetup -Force
    $registrationTouched = $true
    if (-not (Test-Path $registration)) { $null = New-Item $registration -Force }
    $values = @{DisplayName='Time Card Hardware Setup';DisplayVersion='1.55.0.0';Publisher='Ahmad Byagowi';
        HelpLink='mailto:clk@wiwistamp.com';InstallLocation=$target;
        UninstallString=('"'+$installedSetup+'" /uninstall');ModifyPath=('"'+$installedSetup+'"');NoModify=0;NoRepair=0}
    foreach ($key in $values.Keys) { Set-ItemProperty $registration $key $values[$key] }
    $alreadyInstalled = $false
    $driverMembers = @($manifest.Files | Where-Object { $_.Path.StartsWith('Driver\') })
    foreach ($stored in @(Get-ChildItem -Path (Join-Path $systemDirectory 'DriverStore\FileRepository\timecard.inf_amd64_*') -Directory)) {
        $matches = $true
        foreach ($file in $driverMembers) {
            $path = Join-Path $stored.FullName $file.Path.Substring(7)
            if (-not (Test-Path -LiteralPath $path) -or (Get-FileHash -LiteralPath $path).Hash -ne $file.SHA256) { $matches = $false; break }
        }
        if ($matches) { $alreadyInstalled = $true; break }
    }
    $controllers = @(Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match '^PCI\\VEN_(1D9B&DEV_0400|18D4&DEV_1008|2163&DEV_1008|1AD7&DEV_A000)' })
    $healthy = @($controllers | Where-Object Status -ne 'OK').Count -eq 0
    $reboot = $false
    if ($alreadyInstalled -and $healthy) {
        Write-Output 'The identical signed driver package is already installed. Driver rebinding is unnecessary.'
    } else {
    # DiInstallDriver selects the best matching package and does not force a downgrade.
    Add-Type @'
using System;
using System.Runtime.InteropServices;
public static class TimeCardDriverSetup {
    [DllImport("newdev.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    [DefaultDllImportSearchPaths(DllImportSearchPath.System32)]
    public static extern bool DiInstallDriver(IntPtr parent, string inf, uint flags, out bool reboot);
}
'@
    if (-not [TimeCardDriverSetup]::DiInstallDriver([IntPtr]::Zero,(Join-Path $payload 'Driver\timecard.inf'),0,[ref]$reboot)) {
        throw (New-Object ComponentModel.Win32Exception([Runtime.InteropServices.Marshal]::GetLastWin32Error()))
    }
    }
    if ($TgpioProfile) {
        & (Join-Path $payload 'Tgpio\Install-SignedDriver.ps1') -Profile $TgpioProfile | Write-Output
    }
    Write-Output ('Time Card hardware setup completed. Restart required: ' + $reboot)
    if ($reboot) { exit 3010 }
} catch {
    $failure = $_
    Stop-Service $service -ErrorAction SilentlyContinue
    if ($created) { & (Join-Path $systemDirectory 'sc.exe') delete $service | Out-Null }
    elseif ($oldPath) { & (Join-Path $systemDirectory 'sc.exe') config $service binPath= $oldPath | Out-Null }
    if ($promoted -and (Test-Path $target)) { Remove-Item -LiteralPath $target -Recurse -Force }
    if (Test-Path $backup) { Move-Item -LiteralPath $backup -Destination $target }
    if ($policyTouched) {
        Remove-Item $policy -Recurse -Force -ErrorAction SilentlyContinue
        if ($hadPolicy) { & (Join-Path $systemDirectory 'reg.exe') import $policyBackup | Out-Null }
    }
    if ($registrationTouched) {
        Remove-Item $registration -Recurse -Force -ErrorAction SilentlyContinue
        if ($hadRegistration) { & (Join-Path $systemDirectory 'reg.exe') import $registrationBackup | Out-Null }
    }
    if ($wasRunning) { Start-Service $service -ErrorAction SilentlyContinue }
    throw $failure
} finally {
    $lock.Dispose()
    Remove-Item -LiteralPath $stage,$backup,$policyBackup,$registrationBackup -Recurse -Force -ErrorAction SilentlyContinue
}
