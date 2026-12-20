#Requires -Version 5.1
#Requires -RunAsAdministrator
[CmdletBinding()]
param(
    [Parameter(Mandatory=$true)][string]$PayloadDirectory,
    [ValidatePattern('^S-1-5-21-[0-9-]+$')][string]$OperatorSid,
    # 0 preserves existing roles, 1 revokes writes, 2 grants configuration.
    # Card access 3 additionally enables sensitive maintenance.
    [ValidateRange(0,3)][int]$CardAccess = 0,
    [ValidateRange(0,2)][int]$PinAccess = 0,
    [ValidateSet('W890','Z890','FE00Dual','FE00Single')][string]$TgpioProfile,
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
function Test-IdleTgpioBlock([int]$Block, [object]$Status) {
    # The driver can retain EP_TOGGLE after disabling a periodic output.
    # Require one complete readback, a disabled block and cleared timers.
    return ($Status -is [string] -and
        $Status -cmatch "^block $($Block): mode=off ctl=0x0[08] compv=0 piv=0 events=[0-9]+ flop=(low|high)$")
}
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
if (($CardAccess -or $PinAccess) -and !$OperatorSid) { throw 'Select a user for permission changes.' }
$payload = [IO.Path]::GetFullPath($PayloadDirectory)
$manifest = Get-Content -LiteralPath (Join-Path $payload 'payload.json') -Raw | ConvertFrom-Json
if ($manifest.Version -ne '1.56.0.0') { throw 'Unsupported hardware setup payload version' }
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
$skipTgpio = $false
if ($TgpioProfile) {
    $plan = & (Join-Path $payload 'Tgpio\Install-SignedDriver.ps1') -Profile $TgpioProfile -ValidateOnly
    if ($plan.Profile -ne $TgpioProfile -or $plan.BlockCount -notin 1,2) { throw 'Invalid TGPIO preflight.' }
    Write-Output $plan
    $current = Get-CimInstance Win32_SystemDriver -Filter "Name='tgpio'"
    $nodes = @(Get-PnpDevice -PresentOnly | Where-Object { $_.HardwareID -contains 'ROOT\TGPIO' })
    if ($current -and $current.State -eq 'Running' -and $nodes.Count -eq 1 -and $nodes[0].Status -eq 'OK') {
        $path = $current.PathName -replace '^\\\?\?\\',''
        $expected = Join-Path $payload 'Tgpio\releases\18.0.0.4\Driver\tgpio.sys'
        $address = [int]$plan.Block0
        $second = [int]$plan.Block1
        $useSecond = $plan.BlockCount - 1
        $key = Get-Item 'HKLM:\SYSTEM\CurrentControlSet\Services\tgpio\Parameters'
        if ((Get-FileHash -LiteralPath $path).Hash -eq (Get-FileHash $expected).Hash -and
            $key.GetValue('Addr0Low') -eq $address -and $key.GetValue('Addr1Low') -eq $second -and
            $key.GetValue('Addr0High') -eq 0 -and $key.GetValue('Addr1High') -eq 0 -and
            $key.GetValue('MmioSize') -eq 0x38 -and $key.GetValue('UseSecond') -eq $useSecond) {
            $ctl = Join-Path $payload 'Tgpio\releases\18.0.0.4\Tools\tgpioctl.exe'
            & $ctl info
            if ($LASTEXITCODE) { throw 'Close active timing applications and retry the driver check.' }
            foreach ($i in 0..$useSecond) {
                $state = & $ctl status $i
                if ($LASTEXITCODE -or !(Test-IdleTgpioBlock $i $state)) { throw 'Stop active TGPIO pins before setup.' }
            }
            Write-Output "Verified existing $TgpioProfile TGPIO driver and profile. No rebinding required."
            $skipTgpio = $true
        }
    }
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
    Invoke-SC -Arguments @('description',$service,'Local authorized access to Time Card hardware for Time Card Studio.')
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
    function Set-Role([string]$Name, [bool]$Enabled) {
        $role = Join-Path $policy $Name
        if ($Enabled) {
            if (-not (Test-Path $role)) { $null = New-Item $role -Force }
            $null = New-ItemProperty $role -Name $OperatorSid -Value 1 -PropertyType DWord -Force
        } elseif ((Test-Path $role) -and (Get-Item $role).GetValueNames() -contains $OperatorSid) {
            Remove-ItemProperty $role -Name $OperatorSid
        }
    }
    if ($CardAccess -ne 0) {
        Set-Role 'Operators' ($CardAccess -ge 2)
        Set-Role 'Maintainers' ($CardAccess -eq 3)
    }
    if ($PinAccess -ne 0) { Set-Role 'TgpioOperators' ($PinAccess -eq 2) }
    Start-Service $service
    (Get-Service $service).WaitForStatus('Running',[TimeSpan]::FromSeconds(30))
    # Keep the standalone, signed setup for repair/removal through Installed Apps.
    $setup = Join-Path $payload 'TimeCardHardwareSetup.exe'
    $installedSetup = Join-Path $target 'TimeCardHardwareSetup.exe'
    Copy-Item -LiteralPath $setup -Destination $installedSetup -Force
    $registrationTouched = $true
    if (-not (Test-Path $registration)) { $null = New-Item $registration -Force }
    $values = @{DisplayName='Time Card Hardware Setup';DisplayVersion='1.56.0.0';Publisher='Ahmad Byagowi';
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
    if ($TgpioProfile -and !$skipTgpio) {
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
