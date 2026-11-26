# Builds dist\CaptureBoost-Setup.exe: one file that installs the whole app for the
# current user (no admin), with desktop + Start Menu shortcuts and an entry in
# Apps & features. The payload is the portable zip, appended to the compiled stub.
param(
    [string]$OutputPath
)

$ErrorActionPreference = 'Stop'

$appRoot = Split-Path -Parent $PSScriptRoot
$dist = Join-Path $appRoot 'dist'
if (-not (Test-Path -LiteralPath $dist)) { New-Item -ItemType Directory -Path $dist -Force | Out-Null }
if (-not $OutputPath) { $OutputPath = Join-Path $dist 'CaptureBoost-Setup.exe' }

$payload = Join-Path $dist 'CaptureBoost-portable.zip'
if (-not (Test-Path -LiteralPath $payload)) {
    Write-Output 'no portable zip yet - building it first'
    & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot 'make-portable.ps1') | Out-Null
    if (-not (Test-Path -LiteralPath $payload)) { throw 'make-portable.ps1 did not produce CaptureBoost-portable.zip' }
}

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path -LiteralPath $csc)) { throw 'The .NET Framework C# compiler (csc.exe) was not found - it ships with Windows 10/11.' }

$version = '1.0'
$match = Select-String -Path (Join-Path $appRoot 'CaptureBoost.ps1') -Pattern "\`$script:Version = '([0-9.]+)'" | Select-Object -First 1
if ($match) { $version = $match.Matches[0].Groups[1].Value }

$staging = Join-Path $dist 'installer-stub'
if (Test-Path -LiteralPath $staging) { Remove-Item -LiteralPath $staging -Recurse -Force }
New-Item -ItemType Directory -Path $staging -Force | Out-Null

try {
    $source = Get-Content -LiteralPath (Join-Path $appRoot 'installer\Setup.cs') -Raw
    $source = $source.Replace('@VERSION@', $version)
    $sourcePath = Join-Path $staging 'Setup.cs'
    Set-Content -LiteralPath $sourcePath -Value $source -Encoding UTF8

    $stub = Join-Path $staging 'stub.exe'
    $arguments = @(
        '/nologo', '/target:winexe', '/platform:anycpu', '/optimize+',
        '/r:System.dll', '/r:System.Drawing.dll', '/r:System.Windows.Forms.dll',
        '/r:System.IO.Compression.dll', '/r:System.IO.Compression.FileSystem.dll',
        ('/out:' + $stub)
    )
    $icon = Join-Path $appRoot 'Capture Boost.ico'
    if (Test-Path -LiteralPath $icon) { $arguments += [string]('/win32icon:' + $icon) }
    $arguments += $sourcePath

    & $csc @arguments
    if ($LASTEXITCODE -ne 0) { throw ('csc.exe failed with exit code ' + $LASTEXITCODE) }
    if (-not (Test-Path -LiteralPath $stub)) { throw 'csc.exe did not produce the installer stub' }

    if (Test-Path -LiteralPath $OutputPath) { Remove-Item -LiteralPath $OutputPath -Force }
    Copy-Item -LiteralPath $stub -Destination $OutputPath

    $zipBytes = [System.IO.File]::ReadAllBytes($payload)
    $stream = [System.IO.File]::Open($OutputPath, [System.IO.FileMode]::Append, [System.IO.FileAccess]::Write)
    try {
        $stream.Write($zipBytes, 0, $zipBytes.Length)
        $lengthBytes = [System.BitConverter]::GetBytes([int64]$zipBytes.Length)
        $stream.Write($lengthBytes, 0, 8)
        $magic = [System.Text.Encoding]::ASCII.GetBytes('CAPBOOSTPAYLOAD1')
        $stream.Write($magic, 0, 16)
    }
    finally { $stream.Dispose() }
}
finally {
    Remove-Item -LiteralPath $staging -Recurse -Force -ErrorAction SilentlyContinue
}

$mb = [math]::Round((Get-Item -LiteralPath $OutputPath).Length / 1MB, 1)
Write-Output ('installer: ' + $OutputPath + '  (' + $mb + ' MB, version ' + $version + ')')
Write-Output 'Double-click it on any Windows 10/11 PC: no admin, no other installs.'
