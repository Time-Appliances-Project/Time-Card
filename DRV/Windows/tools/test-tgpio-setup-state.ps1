#Requires -Version 5.1
$ErrorActionPreference = 'Stop'
# Test the installer predicate without loading the elevated install script.
$path = Join-Path $PSScriptRoot '..\install-hardware-broker.ps1'
$errors = $null
$ast = [Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
if ($errors) { throw $errors[0] }
$predicate = $ast.Find({ param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Test-IdleTgpioBlock' }, $true)
. ([scriptblock]::Create($predicate.Extent.Text))
foreach ($i in 0,1) {
    $idle = "block $($i): mode=off ctl=0x08 compv=0 piv=0 events=37 flop=low"
    foreach ($valid in $idle,$idle.Replace('0x08','0x00'),$idle.Replace('low','high')) {
        if (!(Test-IdleTgpioBlock $i $valid)) { throw "Rejected idle state $valid" }
    }
    foreach ($bad in $null,'',$idle.Replace('off','input'),$idle.Replace('off','output'),
        $idle.Replace('0x08','0x09'),$idle.Replace('0x08','0x18'),$idle.Replace('0x08','0x080'),
        $idle.Replace('compv=0','compv=100'),$idle.Replace('piv=0','piv=1'),"$idle error") {
        if (Test-IdleTgpioBlock $i $bad) { throw "Accepted unsafe state $bad" }
    }
    if ((Test-IdleTgpioBlock (1-$i) $idle) -or (Test-IdleTgpioBlock $i @($idle,$idle))) {
        throw 'Wrong or ambiguous pin status accepted'
    }
}
'PASS TGPIO setup accepts idle 0x00 and 0x08 only with both timers cleared'
