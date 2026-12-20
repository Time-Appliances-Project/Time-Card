#Requires -RunAsAdministrator
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$payload = Join-Path $root 'out\hardware-setup-stage'
$setup = Join-Path $root 'out\TimeCardHardwareSetup-1.56.0-x64-qualification.exe'
$script = Join-Path $root 'install-hardware-broker.ps1'
& "$root\tools\test-tgpio-setup-state.ps1"
$policy = 'HKLM:\SOFTWARE\TimeCard\HardwareBroker'
$name = 'TimeCardHardwareBroker'
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if (Get-Service $name -ErrorAction SilentlyContinue) { throw 'Setup tests require an isolated machine without the production broker.' }
# Exercise a genuinely fresh registry parent after protocol tests.
$parent = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\TimeCard')
if ($parent) {
    $empty = $parent.SubKeyCount -eq 0 -and $parent.ValueCount -eq 0
    $parent.Dispose()
    if ($empty) { Remove-Item 'HKLM:\SOFTWARE\TimeCard' }
}
Copy-Item $setup (Join-Path $payload 'TimeCardHardwareSetup.exe')
function Run-Setup([string[]]$Options) {
    & powershell.exe -NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $script -PayloadDirectory $payload @Options
    if ($LASTEXITCODE -notin @(0,3010)) { throw "Setup exited $LASTEXITCODE" }
}
try {
    # Exercise the same extraction and install path as the Install / repair button.
    # Direct invocation of the staged script misses failures in the embedded ZIP.
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.IO.Compression
    $assembly = [Reflection.Assembly]::LoadFrom($setup)
    $install = $assembly.GetType('TimeCardHardwareSetup.SetupWindow', $true).GetMethod('RunSetup', [Reflection.BindingFlags]'NonPublic,Static')
    $install.Invoke($null, [object[]]@($false, $sid, 3, 2, $null))
    if ((Get-Service $name).Status -ne 'Running') { throw 'Installed service is not running' }
    if ((Get-ItemProperty ($policy+'\Maintainers')).$sid -ne 1) { throw 'Maintenance grant missing' }
    if ((Get-ItemProperty ($policy+'\TgpioOperators')).$sid -ne 1) { throw 'TGPIO grant missing' }
    $otherSid = 'S-1-5-21-111111-222222-333333-44444'
    $null = New-ItemProperty ($policy+'\Operators') -Name $otherSid -Value 1 -PropertyType DWord
    $install.Invoke($null, [object[]]@($false, $null, 0, 0, $null))
    if ((Get-ItemProperty ($policy+'\Maintainers')).$sid -ne 1 -or (Get-ItemProperty ($policy+'\TgpioOperators')).$sid -ne 1) { throw 'Defaults altered existing access' }
    Run-Setup -Options @('-Qualification','-OperatorSid',$sid,'-PinAccess','1')
    if ((Get-ItemProperty ($policy+'\Maintainers')).$sid -ne 1) { throw 'TGPIO update changed Time Card permissions' }
    if ((Get-ItemProperty ($policy+'\TgpioOperators')).PSObject.Properties.Name -contains $sid) { throw 'TGPIO revoke failed' }
    Run-Setup -Options @('-Qualification','-OperatorSid',$sid,'-CardAccess','1')
    if ((Get-ItemProperty ($policy+'\Operators')).$otherSid -ne 1) { throw 'Repair removed another operator permission' }
    if ((Get-ItemProperty ($policy+'\Operators')).PSObject.Properties.Name -contains $sid) { throw 'Configuration permission was not revoked' }
    if ((Get-ItemProperty ($policy+'\Maintainers') -ErrorAction SilentlyContinue).PSObject.Properties.Name -contains $sid) { throw 'Maintenance permission was not revoked' }
    if ((Get-ItemProperty ($policy+'\TgpioOperators') -ErrorAction SilentlyContinue).PSObject.Properties.Name -contains $sid) { throw 'TGPIO configuration permission was not revoked' }
    $binary = Join-Path $env:ProgramFiles 'Time Card\Hardware Broker\1.56.0.0\TimeCardBroker.exe'
    if (-not (Test-Path (Join-Path (Split-Path $binary) 'LICENSES.txt'))) { throw 'Redistribution notices are missing' }
    $hash = (Get-FileHash $binary).Hash
    if ($hash -ne (Get-FileHash (Join-Path $payload 'Broker\TimeCardBroker.exe')).Hash) { throw 'Installed broker differs from built broker' }
    $userWrite = @((Get-Acl (Split-Path $binary)).Access | Where-Object {
        $_.IdentityReference.Translate([Security.Principal.SecurityIdentifier]).Value -eq 'S-1-5-32-545' -and
        $_.AccessControlType -eq 'Allow' -and ($_.FileSystemRights -band [Security.AccessControl.FileSystemRights]::Write)
    })
    if ($userWrite.Count) { throw 'Ordinary users can write the installed executable directory' }
    # Unsigned production installation must fail before changing the service.
    $errorLog = Join-Path $root 'out\unsigned-production-rejection.log'
    $rejected = Start-Process -FilePath powershell.exe -ArgumentList @('-NoProfile','-NonInteractive','-ExecutionPolicy','Bypass','-File',('"'+$script+'"'),'-PayloadDirectory',('"'+$payload+'"')) -RedirectStandardError $errorLog -Wait -PassThru -NoNewWindow
    if ($rejected.ExitCode -eq 0) { throw 'Unsigned production broker was accepted' }
    if ((Get-Content $errorLog -Raw) -notmatch 'production hardware broker must be Authenticode signed') { throw 'Production installer failed for an unexpected reason' }
    if ((Get-Service $name).Status -ne 'Running' -or (Get-FileHash $binary).Hash -ne $hash) { throw 'Rejected setup modified the service' }
    Write-Output 'PASS: hardware setup install, repair, permission revocation, file ACL and unsigned production rejection'
} finally {
    Run-Setup -Options @('-Uninstall')
    if (Get-Service $name -ErrorAction SilentlyContinue) { throw 'Broker uninstall did not remove the service' }
    if (Test-Path $policy) { throw 'Broker uninstall did not remove permissions' }
}
Write-Output 'PASS: hardware broker removal'
