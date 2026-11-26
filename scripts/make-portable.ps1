# Builds dist\CaptureBoost-portable.zip: the client together with the Lossless Scaling
# build and ffplay, in one folder that runs on any Windows 10/11 PC (PowerShell 5.1 is
# built in). Machine-specific paths are blanked so the copy detects hardware on the PC
# it lands on.
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

$appRoot = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $appRoot 'dist'
if (-not $OutputPath) { $OutputPath = Join-Path $dist 'CaptureBoost-portable.zip' }

$staging = Join-Path $dist 'CaptureBoost'
if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
New-Item -ItemType Directory -Path $staging -Force | Out-Null

foreach ($file in @('CaptureBoost.ps1', 'Capture Boost.cmd', 'README.md', 'Capture Boost.ico')) {
    $source = Join-Path $appRoot $file
    if (Test-Path -LiteralPath $source) { Copy-Item -LiteralPath $source -Destination $staging }
}
Copy-Item -LiteralPath (Join-Path $appRoot 'scripts') -Destination (Join-Path $staging 'scripts') -Recurse

# The bundled players travel with the app: no installs on the target PC.
foreach ($folder in @('Lossless Scaling', 'ffmpeg')) {
    $source = Join-Path $appRoot $folder
    if (Test-Path -LiteralPath $source) {
        Copy-Item -LiteralPath $source -Destination (Join-Path $staging $folder) -Recurse
        Write-Output ('bundled: ' + $folder)
    }
    else {
        Write-Output ('missing: ' + $folder + ' (the app will look for it on the target PC instead)')
    }
}

# Ship a clean config: let the app write its own defaults in a temp folder, so the
# template always has every key (and no path from this machine).
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('cb-tpl-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $tempRoot -Force | Out-Null
try {
    Copy-Item -LiteralPath (Join-Path $appRoot 'CaptureBoost.ps1') -Destination $tempRoot
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $tempRoot 'CaptureBoost.ps1') -Mode diagnose | Out-Null
    Copy-Item -LiteralPath (Join-Path $tempRoot 'config.json') -Destination (Join-Path $staging 'config.json')

    # The app auto-detects on startup, which can fill these in; a template must not
    # carry this machine's paths.
    $portablePath = Join-Path $staging 'config.json'
    $template = Get-Content -LiteralPath $portablePath -Raw | ConvertFrom-Json
    $template.losslessScalingPath = ''
    $template.captureAppPath = ''
    $template.captureWindowTitle = ''
    $template.ffplayPath = ''
    $template.ffmpegPath = ''
    $template.captureDevice = ''
    $template | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $portablePath -Encoding UTF8
}
finally {
    Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
}

if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force }
Add-Type -AssemblyName System.IO.Compression.FileSystem
[System.IO.Compression.ZipFile]::CreateFromDirectory(
    $staging,
    $OutputPath,
    [System.IO.Compression.CompressionLevel]::Optimal,
    $false)
Remove-Item -LiteralPath $staging -Recurse -Force

$megabytes = [math]::Round((Get-Item -LiteralPath $OutputPath).Length / 1MB, 1)
Write-Output ('portable build: ' + $OutputPath + '  (' + $megabytes + ' MB)')
Write-Output 'Copy it anywhere, unzip, double-click "Capture Boost.cmd". Lossless Scaling and ffplay are inside.'
