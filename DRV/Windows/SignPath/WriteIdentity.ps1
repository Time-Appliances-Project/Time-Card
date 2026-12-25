#Requires -Version 5.1
param(
    [Parameter(Mandatory)][IO.FileInfo]$Setup,
    [Parameter(Mandatory)][ValidatePattern('^[0-9A-F]{64}$')][string]$Pin
)
$ErrorActionPreference = 'Stop'
$out = Join-Path (Split-Path -Parent $PSScriptRoot) 'out'
$hash = Get-NormalizedPeHash $setup.FullName
if ($setup.Length % 8 -ne 0) { throw 'Unexpected installer alignment' }
@"
namespace TimeCardControlCenter {
    internal static partial class PortableHardwareSetup {
        private const string QualifiedHash = "$hash";
        private const int QualifiedLength = $($setup.Length);
        private const string Publisher = "$pin";
    }
}
"@ | Set-Content -Encoding ASCII -Path "$out\SignPathIdentity.cs"
Write-Output "Bound Studio to installer payload $hash"
