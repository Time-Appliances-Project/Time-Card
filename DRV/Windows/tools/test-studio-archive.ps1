#Requires -Version 5.1
# Exercise filename mapping with inert fixtures. Release signing checks stay in the packager.
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
. "$root\HardwareSigning\StudioArchive.ps1"
$temp = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString())
$null = New-Item -ItemType Directory $temp
try {
    $setup = 'TimeCardHardwareSetup-1.56.0-x64.exe'
    $config = 'TimeCardStudio.exe.config'
    $names = @('TimeCardStudio.exe', $config, $setup, 'MINICOD-LICENSE.txt',
        'THIRD_PARTY_NOTICES.md', 'LICENSE.md', 'TGPIO.md', 'GettingStarted.txt')
    foreach ($name in $setup, $config, 'MINICOD-LICENSE.txt', 'THIRD_PARTY_NOTICES.md') {
        Set-Content -LiteralPath "$temp\$name" -Value "Fixture $name"
    }
    $zip = "$temp\test.zip"
    foreach ($inputName in 'TimeCardStudio.exe','TimeCardControlCenter.exe') {
        Set-Content -LiteralPath "$temp\$inputName" -Value "Fixture $inputName"
        Write-StudioArchive -Destination $zip -Studio "$temp\$inputName" -Setup "$temp\$setup" `
            -QualifiedDirectory $temp -WindowsRoot $root
        $archive = [IO.Compression.ZipFile]::OpenRead($zip)
        try {
            if (Compare-Object $names $archive.Entries.FullName -CaseSensitive) {
                throw "Incorrect distribution filenames for $inputName"
            }
            $reader = [IO.StreamReader]::new($archive.GetEntry('TimeCardStudio.exe').Open())
            try {
                if ($reader.ReadLine() -cne "Fixture $inputName") { throw 'Incorrect Studio input' }
            } finally { $reader.Dispose() }
        } finally { $archive.Dispose() }
    }
    foreach ($doc in 'GettingStarted.txt','TGPIO.md') {
        $body = Get-Content "$root\TimeCardControlCenter\$doc" -Raw
        if ($body -cnotmatch 'TimeCardStudio\.exe' -or $body -match 'TimeCardControlCenter\.exe') {
            throw "Incorrect launch instructions in $doc"
        }
    }
    Write-Output 'PASS both Studio filenames, release ZIP contents and customer launch instructions.'
} finally {
    Remove-Item -LiteralPath $temp -Recurse -Force
}
