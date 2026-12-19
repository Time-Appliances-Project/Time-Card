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
