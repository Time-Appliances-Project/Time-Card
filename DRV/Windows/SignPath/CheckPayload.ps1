#Requires -Version 5.1
param(
    [Parameter(Mandatory)][string]$Setup,
    [Parameter(Mandatory)][string]$Broker,
    [switch]$Qualification
)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
# Verify the embedded payload against the verified broker and both repository manifests.
$expected = @{ 'Broker/TimeCardBroker.exe' = (Get-FileHash $Broker).Hash }
foreach ($name in 'Driver','Tgpio') {
    $version = if ($name -eq 'Driver') { '1.52.0.0' } else { 'TGPIO-18.0.0.4' }
    foreach ($item in (Get-Content "$root\signed\$version.sha256.json" -Raw | ConvertFrom-Json).Files) {
        $expected.Add("$name/" + $item.Path.Replace('\','/'), $item.SHA256)
    }
}
$expected.Add('install-hardware-broker.ps1', (Get-FileHash "$root\install-hardware-broker.ps1").Hash)
$expected.Add('LICENSES.txt', (Get-FileHash "$root\TimeCardHardwareSetup\LICENSES.txt").Hash)
Add-Type -AssemblyName System.IO.Compression
$asm = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes($setup))
$zip = [IO.Compression.ZipArchive]::new($asm.GetManifestResourceStream('TimeCardHardwareSetup.Payload'), 'Read')
try {
    $items = @($zip.Entries | Where-Object Name)
    $count = $expected.Count
    if ($items.Count -ne $count + 1) { throw 'Unexpected payload size' }
    $reader = [IO.StreamReader]::new($zip.GetEntry('payload.json').Open())
    try { $manifest = $reader.ReadToEnd() | ConvertFrom-Json } finally { $reader.Dispose() }
    if ($manifest.Qualification -ne ([bool]$Qualification) -or $manifest.Version -ne '1.56.0.0' -or
        $manifest.Files.Count -ne $count - 2) { throw 'Unexpected payload manifest' }
    $listed = @{}
    foreach ($file in $manifest.Files) {
        $key = $file.Path.Replace('\','/')
        if ($key -cnotmatch '^(Broker|Driver|Tgpio)/' -or !$expected.ContainsKey($key) -or
            $expected[$key] -ne $file.SHA256) { throw "Unexpected manifest entry $key" }
        $listed.Add($key, $file.SHA256)
    }
    foreach ($entry in $items) {
        $name = $entry.FullName.Replace('\','/')
        if ($name -ceq 'payload.json') { continue }
        $stream = $entry.Open()
        try { $hash = (Get-FileHash -InputStream $stream).Hash } finally { $stream.Dispose() }
        if ($expected[$name] -ne $hash) { throw "Unexpected payload file $name" }
        $expected.Remove($name)
    }
    if ($expected.Count) { throw 'Missing payload files' }
    Write-Output "PASS checked $count embedded files"
} finally { $zip.Dispose() }
