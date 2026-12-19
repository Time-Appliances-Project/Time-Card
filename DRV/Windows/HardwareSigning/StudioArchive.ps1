# Map verified inputs to public names without changing the signed files on disk.
function Write-StudioArchive {
    param(
        [string]$Destination, [string]$Studio, [string]$Setup,
        [string]$QualifiedDirectory, [string]$WindowsRoot, [switch]$Foundation
    )
    $ErrorActionPreference = 'Stop'
    $files = [ordered]@{
        'TimeCardStudio.exe' = $Studio
        'TimeCardStudio.exe.config' = Join-Path $QualifiedDirectory 'TimeCardStudio.exe.config'
        'TimeCardHardwareSetup-1.56.0-x64.exe' = $Setup
        'THIRD_PARTY_NOTICES.md' = Join-Path $QualifiedDirectory 'THIRD_PARTY_NOTICES.md'
        'MINICOD-LICENSE.txt' = Join-Path $QualifiedDirectory 'MINICOD-LICENSE.txt'
        'LICENSE.md' = Join-Path $WindowsRoot '..\..\LICENSE.md'
        'GettingStarted.txt' = Join-Path $WindowsRoot 'TimeCardControlCenter\GettingStarted.txt'
        'TGPIO.md' = Join-Path $WindowsRoot 'TimeCardControlCenter\TGPIO.md'
    }
    if ($Foundation) {
        foreach ($name in 'GettingStarted.txt', 'TGPIO.md') {
            $source = Get-Content -LiteralPath $files[$name] -Raw -Encoding UTF8
            if (!$source.Contains('ASIX Electronics Corporation')) { throw "Review publisher instructions in $name" }
            $files[$name] = Join-Path $QualifiedDirectory $name
            $source.Replace('ASIX Electronics Corporation', 'SignPath Foundation') |
                Set-Content -LiteralPath $files[$name] -Encoding UTF8
        }
    }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $temp = "$Destination.$([Guid]::NewGuid()).tmp"
    try {
        $archive = [IO.Compression.ZipFile]::Open($temp, 'Create')
        try {
            foreach ($name in $files.Keys) {
                $null = [IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
                    $archive, $files[$name], $name)
            }
        } finally { $archive.Dispose() }

        # Publish only after every entry has been read back and matched byte for byte.
        $archive = [IO.Compression.ZipFile]::OpenRead($temp)
        try {
            if ($archive.Entries.Count -ne $files.Count) { throw 'Unexpected offline ZIP contents' }
            foreach ($name in $files.Keys) {
                $entry = $archive.GetEntry($name)
                if (!$entry) { throw "Missing offline ZIP entry: $name" }
                $stream = $entry.Open()
                try { $actual = (Get-FileHash -InputStream $stream -Algorithm SHA256).Hash }
                finally { $stream.Dispose() }
                if ($actual -ne (Get-FileHash -LiteralPath $files[$name] -Algorithm SHA256).Hash) {
                    throw "Offline ZIP content mismatch: $name"
                }
            }
        } finally { $archive.Dispose() }
        Move-Item -LiteralPath $temp -Destination $Destination -Force
    } finally {
        if (Test-Path -LiteralPath $temp) { Remove-Item -LiteralPath $temp -Force }
    }
}
