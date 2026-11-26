# Verifies the two steps PLAY depends on when Lossless Scaling is present, without needing LS:
#   1. key delivery  - the Ctrl+Alt+S sequence really reaches the focused window
#   2. focus hand-off - Focus-Window really makes the picture the foreground window
# The P/Invoke sequences are mirrored from CaptureBoost.ps1 (Focus-Window, Send-BoostHotkey,
# Start-FfplayPreview), so a pass here means the same code shape works on this desktop.
param(
    [string]$FfplayPath = 'C:\Users\jay\AppData\Local\Programs\ffmpeg\ffplay.exe',
    [string]$Device = 'USB3.0 HD Video Capture',
    [string]$PreviewTitle = 'Capture Boost Preview'
)

$ErrorActionPreference = 'Stop'
$script:Failures = 0

function Report([string]$name, [bool]$ok, [string]$detail) {
    if ($ok) { Write-Host ("PASS  {0}  {1}" -f $name, $detail) }
    else { Write-Host ("FAIL  {0}  {1}" -f $name, $detail); $script:Failures++ }
}

Add-Type -Namespace BoostTest -Name Native -MemberDefinition @'
[DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
[DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
[DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
[DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
[DllImport("user32.dll")] public static extern IntPtr SetActiveWindow(IntPtr hWnd);
[DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
[DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool fAttach);
[DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
[DllImport("user32.dll")] public static extern void keybd_event(byte bVk, byte bScan, uint dwFlags, UIntPtr dwExtraInfo);
'@

# Same body as Focus-Window in CaptureBoost.ps1.
function Focus-Window([int64]$handle) {
    $h = [IntPtr]$handle
    if ([BoostTest.Native]::IsIconic($h)) { [void][BoostTest.Native]::ShowWindow($h, 9) }
    $procId = [uint32]0
    $targetThread = [BoostTest.Native]::GetWindowThreadProcessId($h, [ref]$procId)
    $currentThread = [BoostTest.Native]::GetCurrentThreadId()
    [void][BoostTest.Native]::AttachThreadInput($currentThread, $targetThread, $true)
    [void][BoostTest.Native]::BringWindowToTop($h)
    [void][BoostTest.Native]::SetForegroundWindow($h)
    [void][BoostTest.Native]::SetActiveWindow($h)
    [void][BoostTest.Native]::AttachThreadInput($currentThread, $targetThread, $false)
}

# Same body as Send-BoostHotkey in CaptureBoost.ps1, for CTRL+ALT+S.
function Send-BoostHotkey {
    $codes = @([byte]0x11, [byte]0x12)
    $keyCode = [byte][char]'S'
    foreach ($code in $codes) {
        [BoostTest.Native]::keybd_event([byte]$code, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 60
    }
    [BoostTest.Native]::keybd_event($keyCode, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [BoostTest.Native]::keybd_event($keyCode, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 50
    $released = @($codes)
    [array]::Reverse($released)
    foreach ($code in $released) {
        [BoostTest.Native]::keybd_event([byte]$code, 0, 2, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 50
    }
}

function Stop-Quiet([object]$process) {
    if (-not $process) { return }
    try { $process.Kill() } catch { }
}

function Wait-ForFile([string]$path, [int]$seconds) {
    $deadline = (Get-Date).AddSeconds($seconds)
    while ((Get-Date) -lt $deadline) {
        if (Test-Path -LiteralPath $path) { return $true }
        Start-Sleep -Milliseconds 200
    }
    return $false
}

$temp = Join-Path $env:TEMP ('boost-hotkey-' + [guid]::NewGuid().ToString('N'))
$null = New-Item -ItemType Directory -Path $temp -Force
$sinkPath = Join-Path $temp 'sink.ps1'
$keyFile = Join-Path $temp 'key.txt'
$handleFile = Join-Path $temp 'handle.txt'

$sinkCode = @'
param([string]$KeyFile, [string]$HandleFile)
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$form = New-Object System.Windows.Forms.Form
$form.Text = "Boost Key Sink"
$form.Width = 460
$form.Height = 220
$form.StartPosition = "CenterScreen"
$form.KeyPreview = $true
$form.Add_Shown({
    Set-Content -LiteralPath $HandleFile -Value $form.Handle.ToInt64()
    $form.Activate()
})
$form.Add_KeyDown({
    param($s, $e)
    # The modifiers arrive as KeyDown events of their own; only the real key counts.
    if ($e.KeyCode -eq [System.Windows.Forms.Keys]::ControlKey -or
        $e.KeyCode -eq [System.Windows.Forms.Keys]::Menu -or
        $e.KeyCode -eq [System.Windows.Forms.Keys]::ShiftKey) { return }
    $mods = @()
    if ($e.Control) { $mods += "CTRL" }
    if ($e.Alt) { $mods += "ALT" }
    if ($e.Shift) { $mods += "SHIFT" }
    $e.Handled = $true
    $e.SuppressKeyPress = $true
    Set-Content -LiteralPath $KeyFile -Value (($mods -join "+") + "+" + $e.KeyCode.ToString().ToUpper())
    $form.Close()
})
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 12000
$timer.Add_Tick({ Set-Content -LiteralPath $KeyFile -Value "TIMEOUT"; $form.Close() })
$timer.Start()
[void]$form.ShowDialog()
'@
Set-Content -LiteralPath $sinkPath -Value $sinkCode -Encoding UTF8

$sink = $null
$ffplay = $null
try {
    # ---- 1. key delivery ----
    $sink = Start-Process -FilePath 'powershell' -ArgumentList @(
        '-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', $sinkPath,
        '-KeyFile', $keyFile, '-HandleFile', $handleFile) -WindowStyle Hidden -PassThru
    if (Wait-ForFile $handleFile 15) {
        $sinkHandle = [int64](Get-Content -LiteralPath $handleFile -Raw).Trim()
        Report 'sink window' ($sinkHandle -ne 0) ("handle 0x{0:X}" -f $sinkHandle)
        Focus-Window $sinkHandle
        Start-Sleep -Milliseconds 700
        $fg = [BoostTest.Native]::GetForegroundWindow().ToInt64()
        Report 'focus hand-off (sink)' ($fg -eq $sinkHandle) ("foreground 0x{0:X} vs target 0x{1:X}" -f $fg, $sinkHandle)
        Send-BoostHotkey
        if (Wait-ForFile $keyFile 6) {
            Start-Sleep -Milliseconds 200
            $got = (Get-Content -LiteralPath $keyFile -Raw).Trim()
            Report 'hotkey delivered' ($got -eq 'CTRL+ALT+S') ("sink saw '$got'")
        } else {
            Report 'hotkey delivered' $false 'sink never reported a key'
        }
    } else {
        Report 'sink window' $false 'key sink did not start'
    }
    Stop-Quiet $sink

    # ---- 2. focus hand-off onto the real picture ----
    if (-not (Test-Path -LiteralPath $FfplayPath)) {
        Report 'picture focus' $false ("ffplay not found at $FfplayPath")
    } else {
        # Same argument line Start-FfplayPreview builds: one pre-quoted string.
        $argumentLine = '-f dshow -video_size 1920x1080 -framerate 60 -i "video=' + $Device + '"' +
            ' -an -fs -noborder -fflags nobuffer -flags low_delay' +
            ' -probesize 32 -analyzeduration 0 -framedrop -window_title "' + $PreviewTitle + '"'
        $ffplay = Start-Process -FilePath $FfplayPath -ArgumentList $argumentLine -PassThru
        Start-Sleep -Milliseconds 1500
        $picture = $null
        $deadline = (Get-Date).AddSeconds(15)
        while ((Get-Date) -lt $deadline) {
            $candidate = Get-Process -Id $ffplay.Id -ErrorAction SilentlyContinue
            if (-not $candidate) { break }
            $candidate.Refresh()
            if ($candidate.MainWindowHandle -ne 0) { $picture = $candidate.MainWindowHandle.ToInt64(); break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $picture) {
            Report 'picture focus' $false 'ffplay produced no window'
        } else {
            Focus-Window $picture
            Start-Sleep -Milliseconds 900
            $fg = [BoostTest.Native]::GetForegroundWindow().ToInt64()
            Report 'picture is foreground' ($fg -eq $picture) ("foreground 0x{0:X} vs picture 0x{1:X}" -f $fg, $picture)
            Send-BoostHotkey
            Start-Sleep -Milliseconds 500
            Report 'picture survives hotkey' ([bool](Get-Process -Id $ffplay.Id -ErrorAction SilentlyContinue)) 'ffplay still rendering after Ctrl+Alt+S'
        }
    }
}
finally {
    Stop-Quiet $sink
    Stop-Quiet $ffplay
    Start-Sleep -Milliseconds 400
    Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
if ($script:Failures -eq 0) { Write-Host 'HOTKEY TEST OK'; exit 0 }
Write-Host ("HOTKEY TEST FAILED ({0})" -f $script:Failures); exit 1
