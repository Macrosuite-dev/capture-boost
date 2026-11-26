# Capture Boost - environment diagnostic
# Read-only: reports where Lossless Scaling lives, what its settings file looks like,
# and which capture-card windows are currently open.
$ErrorActionPreference = 'SilentlyContinue'

function Line($t) { Write-Output ""; Write-Output ("== " + $t + " ==") }

Line 'PowerShell'
Write-Output ("version: " + $PSVersionTable.PSVersion.ToString())
Write-Output ("edition: " + $PSVersionTable.PSEdition)
Write-Output ("pwsh7  : " + (Get-Command pwsh).Source)

Line 'Lossless Scaling install'
$keys = @(
    'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
    'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
)
Get-ItemProperty $keys | Where-Object { $_.DisplayName -like '*Lossless*' } | ForEach-Object {
    Write-Output ("reg    : " + $_.DisplayName + " | " + $_.InstallLocation)
}

$steamRoot = (Get-ItemProperty 'HKCU:\Software\Valve\Steam').SteamPath
Write-Output ("steam  : " + $steamRoot)

$libs = New-Object System.Collections.ArrayList
if ($steamRoot) { [void]$libs.Add($steamRoot) }
$vdf = Join-Path $steamRoot 'steamapps\libraryfolders.vdf'
if (Test-Path $vdf) {
    Select-String -Path $vdf -Pattern '"path"' | ForEach-Object {
        if ($_.Line -match '"path"\s+"(.+?)"') { [void]$libs.Add(($matches[1] -replace '\\\\', '\')) }
    }
}
foreach ($lib in $libs) {
    $exe = Join-Path $lib 'steamapps\common\Lossless Scaling\LosslessScaling.exe'
    if (Test-Path $exe) { Write-Output ("exe    : " + $exe) }
}
foreach ($p in @("$env:ProgramFiles\Lossless Scaling\LosslessScaling.exe", "${env:ProgramFiles(x86)}\Lossless Scaling\LosslessScaling.exe")) {
    if (Test-Path $p) { Write-Output ("exe    : " + $p) }
}
$lsProc = Get-Process LosslessScaling
if ($lsProc) { Write-Output ("running: yes (pid " + $lsProc.Id + ")") } else { Write-Output 'running: no' }

Line 'Lossless Scaling settings file'
$cfg = Join-Path $env:LOCALAPPDATA 'Lossless Scaling\Settings.xml'
if (Test-Path $cfg) {
    $raw = Get-Content $cfg -Raw
    Write-Output ("path : " + $cfg)
    Write-Output ("bytes: " + $raw.Length)
    Write-Output '---8<---'
    Write-Output $raw
    Write-Output '---8<---'
} else {
    Write-Output 'not found (LS has never been started?)'
}

Line 'Capture-related processes / windows'
Add-Type @'
using System;
using System.Text;
using System.Runtime.InteropServices;
public class CapBoostDiag {
    public delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr h, StringBuilder s, int n);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
}
'@

$rx = 'capture|elgato|cam link|avermedia|live gamer|hd60|4k x|obs|msi|razer|preview|video|stream|usb'
$seen = New-Object System.Collections.ArrayList
$cb = [CapBoostDiag+EnumProc] {
    param($h, $l)
    if ([CapBoostDiag]::IsWindowVisible($h)) {
        $sb = New-Object System.Text.StringBuilder 512
        [void][CapBoostDiag]::GetWindowTextW($h, $sb, 512)
        $title = $sb.ToString()
        if ($title.Length -gt 0) {
            $procId = 0
            [void][CapBoostDiag]::GetWindowThreadProcessId($h, [ref]$procId)
            $name = (Get-Process -Id $procId).ProcessName
            if ($title -match $rx -or $name -match $rx) {
                [void]$seen.Add(("0x{0:X} | {1} | {2}" -f [int64]$h, $name, $title))
            }
        }
    }
    return $true
}
[void][CapBoostDiag]::EnumWindows($cb, [IntPtr]::Zero)
if ($seen.Count -eq 0) { Write-Output 'no capture-like window found (open the capture-card preview and run again)' }
$seen | ForEach-Object { Write-Output $_ }

Line 'All visible top-level windows (for reference)'
$all = New-Object System.Collections.ArrayList
$cb2 = [CapBoostDiag+EnumProc] {
    param($h, $l)
    if ([CapBoostDiag]::IsWindowVisible($h)) {
        $sb = New-Object System.Text.StringBuilder 512
        [void][CapBoostDiag]::GetWindowTextW($h, $sb, 512)
        if ($sb.ToString().Length -gt 0) { [void]$all.Add($sb.ToString()) }
    }
    return $true
}
[void][CapBoostDiag]::EnumWindows($cb2, [IntPtr]::Zero)
$all | Select-Object -First 40 | ForEach-Object { Write-Output ("- " + $_) }
