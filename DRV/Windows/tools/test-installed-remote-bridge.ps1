# SPDX-License-Identifier: BSD-3-Clause
# Author: Ahmad Byagowi
# Hardware integration check, run from ordinary PowerShell or an SSH session.
# Reads installed hardware only; never enables control mode or changes access.
param(
    [Version]$ExpectedVersion = '1.54.1.0',
    [string]$OutputPath
)
$ErrorActionPreference = 'Stop'
$started = Get-Date
$process = $null
$second = $null
function Request($Instance, $Value) {
    $Instance.StandardInput.WriteLine(($Value | ConvertTo-Json -Compress -Depth 8))
    $Instance.StandardInput.Flush()
    $pending = $Instance.StandardOutput.ReadLineAsync()
    if (!$pending.Wait(15000)) { throw 'Helper response timed out.' }
    if (!$pending.Result -or $pending.Result.Length -gt 2097152) { throw 'Invalid response frame.' }
    $reply = $pending.Result | ConvertFrom-Json
    if (!$reply.ok) { throw ('Helper rejected the request: ' + ($reply | ConvertTo-Json -Compress -Depth 4)) }
    return $reply
}
try {
    $package = Get-AppxPackage -Name AhmadByagowi.TimeCardControlCenter
    if (!$package -or $package.Version -ne $ExpectedVersion) { throw 'Expected package is not installed for this account.' }
    $alias = Join-Path $env:LOCALAPPDATA ('Microsoft\WindowsApps\' + $package.PackageFamilyName + '\TimeCardRemoteBridge.exe')
    if (!(Test-Path $alias)) { throw 'Package-specific console alias is missing or disabled.' }
    if (!('TimeCardInstalledBridgeIdentity' -as [type])) {
        Add-Type @"
using System; using System.Text; using System.Runtime.InteropServices;
public static class TimeCardInstalledBridgeIdentity {
 [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern int GetCurrentPackageFamilyName(ref uint length, StringBuilder family);
 [DllImport("kernel32.dll", CharSet=CharSet.Unicode)] public static extern int GetPackageFamilyName(IntPtr process, ref uint length, StringBuilder family);
}
"@
    }
    [uint32]$length = 0
    if ([TimeCardInstalledBridgeIdentity]::GetCurrentPackageFamilyName([ref]$length, $null) -ne 15700) {
        throw 'Run this check outside the package, so inherited identity cannot hide an activation failure.'
    }
    $info = New-Object Diagnostics.ProcessStartInfo
    $info.FileName = $alias
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true
    $process = New-Object Diagnostics.Process
    $process.StartInfo = $info
    if (!$process.Start()) { throw 'Console alias did not start.' }
    $stderr = $process.StandardError.ReadToEndAsync()
    [uint32]$length = 0
    if ([TimeCardInstalledBridgeIdentity]::GetPackageFamilyName($process.Handle, [ref]$length, $null) -ne 122) {
        throw 'Alias-launched helper has no package identity.'
    }
    $family = New-Object Text.StringBuilder ([int]$length)
    if ([TimeCardInstalledBridgeIdentity]::GetPackageFamilyName($process.Handle, [ref]$length, $family) -ne 0 -or
        $family.ToString() -ne $package.PackageFamilyName) { throw 'Unexpected helper package identity.' }
    $inventory = Request $process @{op='snapshot'}
    if ($inventory.data.connected -or $inventory.data.cards.Count -lt 1) {
        throw 'This integration check requires at least one installed, accessible Time Card and explicit selection.'
    }
    $cards = @()
    foreach ($card in $inventory.data.cards) {
        if (!$card.accessible) { throw ('Card is inaccessible: ' + $card.error) }
        $samples = @()
        for ($i = 0; $i -lt 3; $i++) {
            $reply = Request $process @{op='snapshot'; service=$card.id}
            if (!$reply.data.connected -or $reply.data.service -ne $card.id -or
                $reply.data.abi -ne 15 -or $reply.data.errors.Count -ne 0) { throw 'Selected-card snapshot failed.' }
            $samples += $reply.data
        }
        $before = [decimal]$samples[0].phc_seconds * 1000000000 + [decimal]$samples[0].phc_nanoseconds
        $after = [decimal]$samples[2].phc_seconds * 1000000000 + [decimal]$samples[2].phc_nanoseconds
        if ($after -le $before) { throw 'Selected hardware clock did not advance.' }
        $cards += [ordered]@{Service=$card.id; Board=$samples[2].board; Driver=$samples[2].driver; Abi=$samples[2].abi; Samples=3; Advancing=$true}
    }
    $second = New-Object Diagnostics.Process
    $second.StartInfo = $info
    if (!$second.Start() -or $second.Id -eq $process.Id) { throw 'Helper sessions are not independent.' }
    $secondStderr = $second.StandardError.ReadToEndAsync()
    $other = Request $second @{op='snapshot'; service=$inventory.data.cards[-1].id}
    $first = Request $process @{op='snapshot'; service=$inventory.data.cards[0].id}
    if ($other.data.service -ne $inventory.data.cards[-1].id -or $first.data.service -ne $inventory.data.cards[0].id) {
        throw 'Concurrent helper sessions mixed selected cards.'
    }
    $process.StandardInput.WriteLine((@{op='prepare'; service=$inventory.data.cards[0].id; action='source'; args=@('0')} | ConvertTo-Json -Compress))
    $process.StandardInput.Flush()
    $denial = $process.StandardOutput.ReadLineAsync()
    if (!$denial.Wait(15000) -or !$denial.Result -or ($denial.Result | ConvertFrom-Json).ok) {
        throw 'Read-only session did not reject configuration preparation.'
    }
    $missingId = '18446744073709551615'
    if ($inventory.data.cards.id -contains $missingId) { $missingId = '0' }
    $missing = Request $process @{op='snapshot'; service=$missingId}
    if ($missing.data.connected -or $missing.data.service -or $missing.data.errors.Count -eq 0) {
        throw 'Missing selection did not remain disconnected with an explicit error.'
    }
    foreach ($instance in @($second, $process)) {
        $instance.StandardInput.Close()
        if (!$instance.WaitForExit(10000) -or $instance.ExitCode -ne 0) { throw 'Helper did not exit cleanly on EOF.' }
    }
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $result = [ordered]@{Passed=$true; Started=$started.ToString('o'); Completed=(Get-Date -Format o);
        User=$identity.Name; Administrator=([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator);
        NetworkLogon=(@($identity.Groups | ForEach-Object Value) -contains 'S-1-5-2'); Package=$package.PackageFullName;
        SignatureKind=$package.SignatureKind.ToString(); Alias=$alias; UnpackagedParent=$true; HelperPackageIdentity=$family.ToString();
        IndependentSessions=$true; ReadOnlyPreparationDenied=$true; MissingCardRejected=$true; CleanEOF=$true; Cards=$cards}
} catch {
    $result = [ordered]@{Passed=$false; Started=$started.ToString('o'); Error=$_.ToString(); Details=$_.Exception.ToString()}
} finally {
    foreach ($instance in @($second, $process)) {
        if ($instance) {
            try { if (!$instance.HasExited) { $instance.Kill() } } catch { }
            $instance.Dispose()
        }
    }
}
$json = $result | ConvertTo-Json -Depth 6
if ($OutputPath) { $json | Set-Content $OutputPath -Encoding UTF8 }
$json
if (!$result.Passed) { exit 1 }
