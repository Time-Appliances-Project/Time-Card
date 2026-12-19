# SPDX-License-Identifier: BSD-3-Clause
# Deterministic replay against the production assembly. No driver or card needed.
param([switch]$Offline)
$ErrorActionPreference = 'Stop'
$path = if ($Offline) { Join-Path $PSScriptRoot '..\out\signpath-input\TimeCardStudio.exe' }
        else { Join-Path $PSScriptRoot '..\TimeCardControlCenter\bin\Release\TimeCardControlCenter.exe' }
$assembly = [Reflection.Assembly]::LoadFrom((Resolve-Path $path).Path)
$policy = $assembly.GetType('TimeCardControlCenter.GnssLed',$true)
$flags = [Reflection.BindingFlags]'NonPublic,Instance,Static'
$state = [Activator]::CreateInstance($policy,$true)

function New-PvtFrame([uint32]$epoch,[byte]$fix,[byte]$valid,[byte]$satellites) {
    $frame = New-Object byte[] 100
    [byte[]](0xb5,0x62,1,7,92,0) | ForEach-Object -Begin { $index = 0 } -Process { $frame[$index++] = $_ }
    [BitConverter]::GetBytes($epoch).CopyTo($frame,6)
    $frame[26]=$fix
    $frame[27]=$valid
    $frame[29]=$satellites
    $a=0
    $b=0
    for ($i=2;$i -lt 98;$i++) {
        $a=($a+$frame[$i]) -band 255
        $b=($b+$a) -band 255
    }
    $frame[98]=$a
    $frame[99]=$b
    return ,$frame
}
function Add-Frame([byte[]]$frame,[long]$time) {
    $policy.GetMethod('Feed',$flags).Invoke($state,@($frame,$time))
}
function Assert-Indicator([long]$time,[string]$expected,[string]$rgb) {
    $reading=$policy.GetMethod('Current',$flags).Invoke($state,@($time))
    $actual=$policy.GetMethod('Color',$flags).Invoke($null,@($reading)) -join ','
    if ($reading.ToString() -ne $expected -or $actual -ne $rgb) {throw "Expected $expected ($rgb), got $reading ($actual)"}
    "PASS at $time ms $reading ($actual)"
}
$bad=New-PvtFrame 2000 3 1 15
$bad[98]=$bad[98] -bxor 1
Add-Frame $bad 0
Assert-Indicator 0 Unknown '145,64,0'
$good=New-PvtFrame 3000 3 1 15
Add-Frame $good[0..42] 50
Assert-Indicator 50 Unknown '145,64,0'
Add-Frame $good[43..99] 100
Assert-Indicator 100 Locked '0,180,30'
$locked=$policy.GetMethod('Current',$flags).Invoke($state,@([long]100))
$fpga=$policy.GetMethod('Choose',$flags).Invoke($null,@($true,$false,$true,0,$locked))
if ($fpga.ToString() -ne 'NoFix') {throw 'FPGA telemetry must take precedence'}
'PASS FPGA precedence'
Add-Frame $good 4900
Add-Frame (New-PvtFrame 1000 3 1 11) 5000
Assert-Indicator 5100 Unknown '145,64,0'
Add-Frame (New-PvtFrame 4000 0 0 0) 5200
Assert-Indicator 5200 NoFix '180,0,0'
Add-Frame (New-PvtFrame 5000 3 0 7) 5300
Assert-Indicator 5300 Searching '170,78,0'
Add-Frame (New-PvtFrame 6000 5 1 15) 5400
Assert-Indicator 5400 Locked '0,180,30'
$state=[Activator]::CreateInstance($policy,$true)
Assert-Indicator 0 Unknown '145,64,0'
Add-Frame (New-PvtFrame 604799000 0 0 0) 20
Add-Frame (New-PvtFrame 0 3 1 12) 1020
Assert-Indicator 1020 Locked '0,180,30'

$physical = $policy.GetMethod('WiWiPhysicalIndex',$flags)
$map = foreach ($logical in 0..6) { $physical.Invoke($null,@([uint32]$logical)) }
if (($map -join ',') -ne '4,5,2,3,0,1,6') { throw 'WiWi LED channel mapping changed' }
'PASS WiWi GNSS and SMA channel mapping'
$idle = $policy.GetMethod('IsIdleBlueFlag',$flags)
function Assert-BlueFlag([uint32]$led,[uint32]$blue,[uint32]$open,[uint32]$shorted,[bool]$expected) {
    if ($idle.Invoke($null,@($led,$blue,$open,$shorted)) -ne $expected) {
        throw "Unexpected WiWi fault handling for $led, $blue, $open, $shorted"
    }
}
Assert-BlueFlag 0 0 0 0x4000 $true
Assert-BlueFlag 0 1 0 0x4000 $false
Assert-BlueFlag 0 0 0x1000 0x4000 $false
Assert-BlueFlag 0 0 0 0x6000 $false
Assert-BlueFlag 1 0 0 0x4000 $false
Assert-BlueFlag 0 0 0 0 $false
'PASS WiWi OUT15 idle, driven, combined fault and other LED cases'

# Replay the shared passive reader used by the live sky map.
function New-SatelliteFrame([uint32]$epoch,[byte]$version=1,[byte]$count=1) {
    $bytes = [byte[]]::new(28)
    ([byte[]](181,98,1,53,20,0)).CopyTo($bytes,0)
    [BitConverter]::GetBytes($epoch).CopyTo($bytes,6)
    $bytes[10]=$version
    $bytes[11]=$count
    # GPS 12, 42 dB-Hz, 35 degrees elevation, 270 degrees azimuth, used.
    ([byte[]](0,12,42,35,14,1,0,0,8,0,0,0)).CopyTo($bytes,14)
    $a=0
    $b=0
    for ($i=2;$i -lt 26;$i++) {
        $a=($a+$bytes[$i]) -band 255
        $b=($b+$a) -band 255
    }
    $bytes[26]=$a
    $bytes[27]=$b
    return ,$bytes
}
$state=[Activator]::CreateInstance($policy,$true)
$sky=$policy.GetProperty('Sky',$flags)
$time=$policy.GetProperty('SkyEpoch',$flags)
$bad=New-SatelliteFrame 1000
$bad[27]=$bad[27] -bxor 1
Add-Frame $bad 0
Add-Frame (New-SatelliteFrame 1000 2) 1
Add-Frame (New-SatelliteFrame 1000 1 2) 2
Add-Frame (New-SatelliteFrame 604800000) 3
if($null -ne $sky.GetValue($state,$null)){throw 'Malformed sky accepted'}
$frame=New-SatelliteFrame 604799000
Add-Frame $frame[0..13] 10
if($null -ne $sky.GetValue($state,$null)){throw 'Partial sky accepted'}
Add-Frame $frame[14..27] 11
$first=$sky.GetValue($state,$null)
if($time.GetValue($state,$null) -ne 604799000){throw 'Split sky frame lost'}
Add-Frame $frame 12
Add-Frame (New-SatelliteFrame 604798000) 13
if(![object]::ReferenceEquals($first,$sky.GetValue($state,$null))){throw 'Stale satellite data replaced fresh data'}
Add-Frame (New-SatelliteFrame 0) 14
Add-Frame (New-PvtFrame 0 3 1 1) 15
if($time.GetValue($state,$null) -ne 0){throw 'Sky week rollover failed'}
Assert-Indicator 15 Locked '0,180,30'
$factory=$assembly.GetType('TimeCardControlCenter.UbloxClient',$true).GetMethod('SkySnapshot',$flags)
$snap=$factory.Invoke($null,@($sky.GetValue($state,$null),$policy.GetProperty('Navigation',$flags).GetValue($state,$null)))
$sat=$snap.Satellites[0]
if(!$snap.FixValid -or $snap.SatellitesVisible -ne 1 -or !$sat.IsUsed -or $sat.AzimuthDegrees -ne 270 -or $sat.ElevationDegrees -ne 35 -or $sat.CarrierToNoise -ne 42){throw 'Incorrect live geometry or fix'}
Add-Frame (New-SatelliteFrame 1000) 16
$mixed=$factory.Invoke($null,@($sky.GetValue($state,$null),$policy.GetProperty('Navigation',$flags).GetValue($state,$null)))
if($mixed.FixValid){throw 'Unrelated receiver epochs were combined'}
'PASS NAV-SAT checksum, version, length, fragments, duplicate, order, rollover, geometry and NAV-PVT pairing'
