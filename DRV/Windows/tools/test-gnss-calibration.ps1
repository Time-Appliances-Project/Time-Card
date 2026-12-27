# SPDX-License-Identifier: BSD-3-Clause
# Offline checks against the shipped application assembly. No devices opened.
$ErrorActionPreference='Stop'
$exe=Join-Path $PSScriptRoot '..\TimeCardControlCenter\bin\Release\TimeCardControlCenter.exe'
$assembly=[Reflection.Assembly]::LoadFrom((Resolve-Path $exe).Path)
$trace=$assembly.GetType('TimeCardControlCenter.CalibrationTrace',$true)
$core=$assembly.GetType('TimeCardControlCenter.GnssCalibration',$true)
$fit=$trace.GetMethod('Fit',[Reflection.BindingFlags]'Instance,NonPublic')
foreach ($ppm in -2.23,0,4.0123) {
 $r=[Activator]::CreateInstance($trace)
 for($i=0;$i -le 120;$i++){$r.PhaseNs.Add(7500+$i*1000*$ppm)}
 $fit.Invoke($r,@($false))
 if($null -ne $r.Scale -or $null -ne $r.CorrectionPpm){throw 'Unqualified correction'}
 $fit.Invoke($r,@($true))
 if([Math]::Abs($r.Ppm-$ppm) -gt 1e-8 -or [Math]::Abs($r.Scale*(1+$ppm/1e6)-1) -gt 1e-12 -or $r.ResidualNs -gt 1e-5){throw 'Drift estimate or scale'}
}
$r=[Activator]::CreateInstance($trace)
for($i=0;$i -le 60;$i++){$r.PhaseNs.Add(20000*($i%2))}
$fit.Invoke($r,@($true))
if($null -ne $r.Scale){throw 'Unstable correction'}
$static=[Reflection.BindingFlags]'Static,NonPublic'
$covered=$core.GetMethod('Covered',$static)
if($covered.Invoke($null,@([Collections.Generic.List[double]]@(1,2,59),60.0,20.0))){throw 'Stale GNSS'}
$p=$core.GetMethod('Project',$static)
[long]$epoch=1798343720744034553
$o=[long[]]@(-1798315128412225000,0)
$b=[long[]]@(($o[0]-2200),0)
$args1=@([long]($epoch+1000000000),$epoch,1,[long]($epoch+750000000),[long]($epoch+1250000000),$o,$b,$o)
$v=$p.Invoke($null,$args1)
if($v[0] -ne -1100 -or $v[1] -ne 0){throw 'Lost precision across epochs'}
$args1[0]=$epoch
try{$p.Invoke($null,$args1);throw 'Accepted an unbracketed sample'}catch {if($_.Exception.GetBaseException().Message -ne "Unbracketed pulse."){throw}}
'PASS GNSS calibration rates, scale, residuals, freshness, integer timestamps and bracketing'
