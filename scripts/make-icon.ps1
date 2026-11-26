# Draws "Capture Boost.ico" next to the client: a green bolt on a dark rounded tile.
# Run once; the icon ships with the portable build and is loaded by CaptureBoost.ps1.
param(
    [string]$Out
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

$appRoot = Split-Path -Parent $PSScriptRoot
if (-not $Out) { $Out = Join-Path $appRoot 'Capture Boost.ico' }

$size = 256
$inset = 6
$radius = 52

$bitmap = New-Object System.Drawing.Bitmap $size, $size
$graphics = [System.Drawing.Graphics]::FromImage($bitmap)
$graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
$graphics.Clear([System.Drawing.Color]::Transparent)

$tile = New-Object System.Drawing.Drawing2D.GraphicsPath
$tile.AddArc($inset, $inset, $radius, $radius, 180, 90)
$tile.AddArc(($size - $inset - $radius), $inset, $radius, $radius, 270, 90)
$tile.AddArc(($size - $inset - $radius), ($size - $inset - $radius), $radius, $radius, 0, 90)
$tile.AddArc($inset, ($size - $inset - $radius), $radius, $radius, 90, 90)
$tile.CloseFigure()

$tileBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 24, 26, 31))
$graphics.FillPath($tileBrush, $tile)

$bolt = @(
    (New-Object System.Drawing.Point 152, 24),
    (New-Object System.Drawing.Point 68, 150),
    (New-Object System.Drawing.Point 120, 150),
    (New-Object System.Drawing.Point 102, 232),
    (New-Object System.Drawing.Point 190, 104),
    (New-Object System.Drawing.Point 136, 104)
)
$boltBrush = New-Object System.Drawing.SolidBrush ([System.Drawing.Color]::FromArgb(255, 62, 199, 106))
$graphics.FillPolygon($boltBrush, [System.Drawing.Point[]]$bolt)

$graphics.Dispose()

$handle = $bitmap.GetHicon()
$icon = [System.Drawing.Icon]::FromHandle($handle)
$stream = [System.IO.File]::Create($Out)
$icon.Save($stream)
$stream.Close()
$icon.Dispose()
$bitmap.Dispose()

Write-Output ('icon: ' + $Out)
