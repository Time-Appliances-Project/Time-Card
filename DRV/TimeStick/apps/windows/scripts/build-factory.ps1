param([string]$Python = 'python')
$ErrorActionPreference='Stop'
$root = (Resolve-Path "$PSScriptRoot\..").Path
$assets = (Resolve-Path "$root\..\mobile\modules\timestick-native\ios\FactoryFirmware").Path
$stage=Join-Path ([IO.Path]::GetTempPath()) ("ispcs-factory-"+[Guid]::NewGuid().ToString("N"))
try {
  New-Item -ItemType Directory "$stage\firmware" -Force | Out-Null
  foreach ($name in @('persistent-public.der','TimeStick-V3-74.tspkg','resident71-code.bin','resident71-data.bin','timing74-code.bin')) { Copy-Item (Join-Path $assets $name) "$stage\firmware" }
  & $Python -m PyInstaller --clean --noconfirm --onefile --name TimeStick-Factory --distpath "$root\bench" --workpath "$stage\work" --specpath $stage --add-data "$stage\firmware;firmware" "$root\factory\factory74.py"
  if ($LASTEXITCODE) {throw 'Factory helper build failed'}
  & "$root\bench\TimeStick-Factory.exe" check-assets
  if ($LASTEXITCODE) {throw 'Factory asset verification failed'}
} finally { if(Test-Path $stage){Remove-Item -Recurse -Force $stage} }
