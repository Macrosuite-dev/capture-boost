<#
  Capture Boost
  One button: capture card -> fullscreen picture -> Lossless Scaling frame generation.

  Runs on Windows PowerShell 5.1. No dependencies, no install, no admin.

  Modes:
    gui        (default) the client window
    play       same as the PLAY button, then exit
    stop       close the picture and switch frame generation off
    setup      detect + save ffplay / capture device / Lossless Scaling
    configure  turn Lossless Scaling's frame generation on (LSFG 3, x2, target fps)
    diagnose   print what was detected
    selftest   build the UI without showing it
#>
[CmdletBinding()]
param(
    [ValidateSet('gui', 'play', 'stop', 'setup', 'configure', 'diagnose', 'selftest')]
    [string]$Mode = 'gui'
)

$ErrorActionPreference = 'Stop'

$script:Root = Split-Path -Parent $MyInvocation.MyCommand.Path
$script:SelfPid = $PID
$script:Cfg = $null
$script:MainForm = $null
$script:LogBox = $null
$script:StatusLabel = $null
$script:AppIcon = $null
$script:Version = '1.5'
$script:Overlay = $null
$script:OverlayTimer = $null
$script:OverlayReal = $null
$script:OverlayGen = $null
$script:OverlayState = $null
$script:RealFps = 0
$script:CardFps = 0
$script:RealFpsMeasured = $false
$script:DisplayRefresh = 0
$script:FfplayLog = ''
$script:PictureHandle = 0
$script:CmbPreset = $null
$script:PresetBusy = $false
$script:Boosting = $false
$script:PresetMenuItems = @{}
$script:AudioBar = $null
$script:AudioBarTimer = $null
$script:AudioVolumeLabel = $null
$script:AudioSlider = $null
$script:AudioMuteButton = $null
$script:AudioCaption = $null
$script:AudioSliderBusy = $false
$script:HotkeyWindow = $null

# Config lives next to the app so a copied folder is a working install. Read-only
# locations (USB stick, Program Files) fall back to AppData.
$script:CfgPath = Join-Path $script:Root 'config.json'
try {
    $probe = Join-Path $script:Root ('.write-probe-' + [guid]::NewGuid().ToString('N'))
    Set-Content -LiteralPath $probe -Value 'ok' -ErrorAction Stop
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
}
catch {
    $fallbackDir = Join-Path $env:LOCALAPPDATA 'CaptureBoost'
    if (-not (Test-Path -LiteralPath $fallbackDir)) { New-Item -ItemType Directory -Path $fallbackDir -Force | Out-Null }
    $script:CfgPath = Join-Path $fallbackDir 'config.json'
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

if (-not ('CapBoostNative' -as [type])) {
    Add-Type -TypeDefinition @'
using System;
using System.Text;
using System.Runtime.InteropServices;

public static class CapBoostNative
{
    public delegate bool EnumWindowsProc(IntPtr hWnd, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)]
    public struct RECT { public int Left, Top, Right, Bottom; }

    [StructLayout(LayoutKind.Sequential)]
    public struct MONITORINFO { public int cbSize; public RECT rcMonitor; public RECT rcWork; public uint dwFlags; }

    [DllImport("user32.dll")] public static extern bool EnumWindows(EnumWindowsProc cb, IntPtr lParam);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetWindowTextW(IntPtr hWnd, StringBuilder text, int maxCount);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] public static extern int GetClassNameW(IntPtr hWnd, StringBuilder text, int maxCount);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hWnd, int nCmdShow);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr SetActiveWindow(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern bool BringWindowToTop(IntPtr hWnd);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint processId);
    [DllImport("kernel32.dll")] public static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] public static extern bool AttachThreadInput(uint idAttach, uint idAttachTo, bool attach);
    [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, UIntPtr extraInfo);
    [DllImport("user32.dll")] public static extern bool GetWindowRect(IntPtr hWnd, out RECT rect);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr hWnd, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern IntPtr MonitorFromWindow(IntPtr hWnd, uint flags);
    [DllImport("user32.dll")] public static extern bool GetMonitorInfoW(IntPtr monitor, ref MONITORINFO info);
}
'@
}

# Windows audio sessions (to set ffplay's own volume from the audio bar) and a window that
# receives the global hotkey. Everything here is per-process, so the PC's own volume and
# other apps are untouched.
if (-not ('CapBoostAudio' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

[ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
class MMDeviceEnumeratorComObject { }

[ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDeviceEnumerator
{
    int EnumAudioEndpoints(int dataFlow, int stateMask, out IntPtr devices);
    int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
}

[ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IMMDevice
{
    int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
}

[ComImport, Guid("77AA99A0-1BD6-484F-8BC7-2C654C9A9B6F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionManager2
{
    int GetAudioSessionControl(IntPtr audioSessionGuid, int flags, out IntPtr sessionControl);
    int GetSimpleAudioVolume(IntPtr audioSessionGuid, int flags, out IntPtr volume);
    int GetSessionEnumerator(out IAudioSessionEnumerator enumerator);
    int RegisterSessionNotification(IntPtr notification);
    int UnregisterSessionNotification(IntPtr notification);
    int RegisterDuckNotification(string sessionId, IntPtr notification);
    int UnregisterDuckNotification(IntPtr notification);
}

[ComImport, Guid("E2F5BB11-0570-40CA-ACDD-3AA01277DEE8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionEnumerator
{
    int GetCount(out int sessionCount);
    int GetSession(int index, out IAudioSessionControl2 session);
}

[ComImport, Guid("BFB7FF88-7239-4FC9-8FA2-07C950BE9C6D"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IAudioSessionControl2
{
    int GetState(out int state);
    int GetDisplayName([MarshalAs(UnmanagedType.LPWStr)] out string name);
    int SetDisplayName([MarshalAs(UnmanagedType.LPWStr)] string value, IntPtr eventContext);
    int GetIconPath([MarshalAs(UnmanagedType.LPWStr)] out string path);
    int SetIconPath([MarshalAs(UnmanagedType.LPWStr)] string value, IntPtr eventContext);
    int GetGroupingParam(out Guid groupingParam);
    int SetGroupingParam(ref Guid groupingParam, IntPtr eventContext);
    int RegisterAudioSessionNotification(IntPtr newNotifications);
    int UnregisterAudioSessionNotification(IntPtr newNotifications);
    int GetSessionIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
    int GetSessionInstanceIdentifier([MarshalAs(UnmanagedType.LPWStr)] out string id);
    int GetProcessId(out int pid);
    int IsSystemSoundsSession();
    int SetDuckingPreference(bool optOut);
}

[ComImport, Guid("87CE5498-68D6-44E5-9215-6DA47EF883D8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface ISimpleAudioVolume
{
    int SetMasterVolume(float level, IntPtr eventContext);
    int GetMasterVolume(out float level);
    int SetMute(bool mute, IntPtr eventContext);
    int GetMute(out bool mute);
}

public static class CapBoostAudio
{
    static ISimpleAudioVolume FindSession(int processId, out float volume, out bool mute)
    {
        volume = 0f;
        mute = false;
        IMMDeviceEnumerator enumerator = (IMMDeviceEnumerator)(new MMDeviceEnumeratorComObject());
        IMMDevice device;
        if (enumerator.GetDefaultAudioEndpoint(0, 1, out device) != 0 || device == null) { return null; }
        Guid iid = typeof(IAudioSessionManager2).GUID;
        object managerObject;
        if (device.Activate(ref iid, 23, IntPtr.Zero, out managerObject) != 0 || managerObject == null) { return null; }
        IAudioSessionManager2 manager = (IAudioSessionManager2)managerObject;
        IAudioSessionEnumerator sessions;
        if (manager.GetSessionEnumerator(out sessions) != 0 || sessions == null) { return null; }
        int count;
        sessions.GetCount(out count);
        for (int i = 0; i < count; i++)
        {
            IAudioSessionControl2 control;
            if (sessions.GetSession(i, out control) != 0 || control == null) { continue; }
            int sessionProcess;
            control.GetProcessId(out sessionProcess);
            if (sessionProcess != processId) { continue; }
            ISimpleAudioVolume simple = control as ISimpleAudioVolume;
            if (simple == null) { continue; }
            float level;
            bool isMuted;
            simple.GetMasterVolume(out level);
            simple.GetMute(out isMuted);
            volume = level;
            mute = isMuted;
            return simple;
        }
        return null;
    }

    public static bool HasSession(int processId)
    {
        float volume;
        bool mute;
        return FindSession(processId, out volume, out mute) != null;
    }

    public static float GetVolume(int processId)
    {
        float volume;
        bool mute;
        FindSession(processId, out volume, out mute);
        return volume;
    }

    public static bool GetMute(int processId)
    {
        float volume;
        bool mute;
        FindSession(processId, out volume, out mute);
        return mute;
    }

    public static bool SetVolume(int processId, float volume)
    {
        if (volume < 0f) { volume = 0f; }
        if (volume > 1f) { volume = 1f; }
        float current;
        bool mute;
        ISimpleAudioVolume simple = FindSession(processId, out current, out mute);
        if (simple == null) { return false; }
        return simple.SetMasterVolume(volume, IntPtr.Zero) == 0;
    }

    public static bool SetMute(int processId, bool mute)
    {
        float volume;
        bool current;
        ISimpleAudioVolume simple = FindSession(processId, out volume, out current);
        if (simple == null) { return false; }
        return simple.SetMute(mute, IntPtr.Zero) == 0;
    }
}

public class CapBoostHotkeyWindow : System.Windows.Forms.NativeWindow
{
    public event EventHandler HotkeyPressed;

    public CapBoostHotkeyWindow() { CreateHandle(new System.Windows.Forms.CreateParams()); }

    [DllImport("user32.dll")] static extern bool RegisterHotKey(IntPtr hWnd, int id, uint fsModifiers, uint vk);
    [DllImport("user32.dll")] static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    public bool Register(int id, uint modifiers, uint key) { return RegisterHotKey(Handle, id, modifiers, key); }
    public void Unregister(int id) { UnregisterHotKey(Handle, id); }

    protected override void WndProc(ref System.Windows.Forms.Message m)
    {
        if (m.Msg == 0x0312)
        {
            EventHandler handler = HotkeyPressed;
            if (handler != null) { handler(this, EventArgs.Empty); }
            return;
        }
        base.WndProc(ref m);
    }
}
'@
}

# Dark colours for the menu bar, so it does not look bolted on to the dark window.
if (-not ('CapBoostMenuColors' -as [type])) {
    Add-Type -ReferencedAssemblies System.Windows.Forms, System.Drawing -TypeDefinition @'
using System.Drawing;
using System.Windows.Forms;
public class CapBoostMenuColors : ProfessionalColorTable
{
    public override Color MenuItemSelected { get { return Color.FromArgb(48, 51, 60); } }
    public override Color MenuItemBorder { get { return Color.FromArgb(58, 62, 72); } }
    public override Color MenuBorder { get { return Color.FromArgb(58, 62, 72); } }
    public override Color ToolStripDropDownBackground { get { return Color.FromArgb(26, 27, 32); } }
    public override Color ImageMarginGradientBegin { get { return Color.FromArgb(26, 27, 32); } }
    public override Color ImageMarginGradientMiddle { get { return Color.FromArgb(26, 27, 32); } }
    public override Color ImageMarginGradientEnd { get { return Color.FromArgb(26, 27, 32); } }
    public override Color SeparatorDark { get { return Color.FromArgb(58, 62, 72); } }
    public override Color SeparatorLight { get { return Color.FromArgb(58, 62, 72); } }
}
'@
}

# ---------------------------------------------------------------- configuration

function Get-DefaultConfig {
    [pscustomobject]@{
        previewTitle         = 'Capture Boost Preview'
        ffplayPath           = ''
        captureDevice        = ''
        captureWidth         = 1920
        captureHeight        = 1080
        captureFps           = 60
        captureAppPath       = ''
        captureWindowTitle   = ''
        windowKeywords       = @('capture boost preview', 'obs64', 'obs', 'streamlabs', 'fullscreen projector',
            'elgato', 'cam link', 'capture', 'avermedia', 'live gamer', 'hd60', '4k x', 'usb video')
        losslessScalingPath  = ''
        hotkeyModifiers      = @('CTRL', 'ALT')
        hotkeyKey            = 'S'
        fullscreenKey        = 'F11'
        sourceFps            = 60
        targetFps            = 120
        showFpsOverlay       = $true
        measureRealFps       = $true
        playAudio            = $true
        audioDevice          = ''
        audioVolume          = 100
        audioHotkeyModifiers = @('CTRL', 'ALT')
        audioHotkeyKey       = 'A'
        ffmpegPath           = ''
        fpsProbeSeconds      = 2
        startCaptureApp      = $true
        maximizePreview      = $true
        pinLosslessOutput    = $true
        minimizeWhilePlaying = $true
        lsWarmupMs           = 3000
        hotkeyDelayMs        = 1200
        waitForWindowSeconds = 20
        activePreset         = 'base'
        presets              = @(Get-DefaultPresets)
        closeLosslessScalingOnStop = $false
    }
}

# Presets: one table drives Configure, PLAY and the tracker. Each preset is a complete
# Lossless Scaling setup plus its target rate; "custom" keeps the numbers from Setup.
function Get-DefaultPresets {
    return @(
        [pscustomobject]@{
            id = 'base'; name = 'Base'; summary = 'tear-free, locked to the screen'
            sourceFps = 60; targetFps = 120; multiplier = 2; mode1 = 'FIXED'; syncMode = 'VSYNC1'
            captureApi = 'WGC'; maxFrameLatency = 3; flowScale = 100
        }
        [pscustomobject]@{
            id = 'smooth120'; name = 'Smooth 120'; summary = 'sync off, 120 fps really output, lowest lag'
            sourceFps = 60; targetFps = 120; multiplier = 2; mode1 = 'FIXED'; syncMode = 'OFF'
            captureApi = 'WGC'; maxFrameLatency = 2; flowScale = 100
        }
        [pscustomobject]@{
            id = 'ultra180'; name = 'Ultra 180'; summary = 'x3, sync off, 180 fps for high refresh screens'
            sourceFps = 60; targetFps = 180; multiplier = 3; mode1 = 'FIXED'; syncMode = 'OFF'
            captureApi = 'WGC'; maxFrameLatency = 2; flowScale = 100
        }
    )
}

function Get-Presets {
    $list = @()
    try { $list = @($script:Cfg.presets) } catch { $list = @() }
    $valid = @($list | Where-Object { $_ -and ([string]$_.id) -and ([int]$_.targetFps -gt 0) })
    if ($valid.Count -gt 0) { return $valid }
    return @(Get-DefaultPresets)
}

function Get-ActivePreset {
    $id = [string]$script:Cfg.activePreset
    if (-not $id -or $id -eq 'custom') { return $null }
    foreach ($preset in (Get-Presets)) { if ([string]$preset.id -eq $id) { return $preset } }
    return $null
}

function Get-PresetName {
    $preset = Get-ActivePreset
    if ($preset) { return [string]$preset.name }
    return 'Custom'
}

function Get-SyncText([string]$syncMode) {
    $value = ([string]$syncMode).Trim().ToUpper()
    if (-not $value -or $value -eq 'OFF') { return 'no sync' }
    if ($value -like 'VSYNC*') { return ('VSync ' + $value.Substring(5)) }
    return $value
}

function Get-PresetSummary($preset) {
    if (-not $preset) { return 'your own numbers from Setup, VSync 1' }
    $bits = @('LSFG 3 x' + [int]$preset.multiplier + ' -> ' + [int]$preset.targetFps + ' fps', (Get-SyncText ([string]$preset.syncMode)))
    if ([string]$preset.summary) { $bits += [string]$preset.summary }
    return ($bits -join '  -  ')
}

function Set-ActivePreset([string]$id) {
    if (-not $id) { return $false }
    if ($id -eq 'custom') {
        $script:Cfg.activePreset = 'custom'
        Save-Config
        return $true
    }
    foreach ($preset in (Get-Presets)) {
        if ([string]$preset.id -ne $id) { continue }
        $script:Cfg.activePreset = $id
        $script:Cfg.sourceFps = [int]$preset.sourceFps
        $script:Cfg.targetFps = [int]$preset.targetFps
        Save-Config
        return $true
    }
    return $false
}

function Read-Config {
    $defaults = Get-DefaultConfig
    if (-not (Test-Path -LiteralPath $script:CfgPath)) {
        $defaults | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:CfgPath -Encoding UTF8
        return $defaults
    }
    try { $loaded = Get-Content -LiteralPath $script:CfgPath -Raw | ConvertFrom-Json }
    catch { return $defaults }

    $merged = @{}
    foreach ($p in $defaults.PSObject.Properties) { $merged[$p.Name] = $p.Value }
    foreach ($p in $loaded.PSObject.Properties) { if ($p.Name -ne '') { $merged[$p.Name] = $p.Value } }

    $keywords = New-Object System.Collections.ArrayList
    foreach ($k in (@($defaults.windowKeywords) + @($merged['windowKeywords']))) {
        if ($k -and -not $keywords.Contains([string]$k)) { [void]$keywords.Add([string]$k) }
    }
    $merged['windowKeywords'] = $keywords.ToArray()

    # The active preset owns the boost numbers, so a hand-edited config cannot disagree
    # with the preset box (e.g. activePreset = ultra180 while targetFps still says 120).
    $activeId = [string]$merged['activePreset']
    if ($activeId -and $activeId -ne 'custom') {
        $match = @(@($merged['presets']) | Where-Object { $_ -and ([string]$_.id -eq $activeId) }) | Select-Object -First 1
        if ($match) {
            $merged['sourceFps'] = [int]$match.sourceFps
            $merged['targetFps'] = [int]$match.targetFps
        }
    }

    return [pscustomobject]$merged
}

function Save-Config {
    $script:Cfg | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $script:CfgPath -Encoding UTF8
}

function Resolve-AppPath([string]$path) {
    if (-not $path) { return '' }
    $p = [System.Environment]::ExpandEnvironmentVariables($path.Trim())
    if (-not $p) { return '' }
    if (-not [System.IO.Path]::IsPathRooted($p)) { $p = Join-Path $script:Root $p }
    if (Test-Path -LiteralPath $p) { return (Resolve-Path -LiteralPath $p).Path }
    return $path
}

# Anything that lives inside this folder is stored as a relative path, so the whole
# folder can be copied to another PC and keep working.
function Get-StoredPath([string]$fullPath) {
    if (-not $fullPath) { return '' }
    try { $full = [System.IO.Path]::GetFullPath($fullPath) } catch { return $fullPath }
    $rootFull = [System.IO.Path]::GetFullPath($script:Root).TrimEnd('\') + '\'
    if ($full.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) {
        return '.\' + $full.Substring($rootFull.Length)
    }
    return $full
}

# ---------------------------------------------------------------- detection

function Find-Ffplay {
    # The copy shipped next to the client wins over anything installed on the PC.
    foreach ($relative in @('ffmpeg\bin\ffplay.exe', 'ffmpeg\ffplay.exe', 'ffplay.exe')) {
        $bundled = Join-Path $script:Root $relative
        if (Test-Path -LiteralPath $bundled) { return (Resolve-Path -LiteralPath $bundled).Path }
    }
    $command = Get-Command ffplay.exe -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\ffmpeg\ffplay.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffplay.exe'),
        "$env:ProgramFiles\ffmpeg\bin\ffplay.exe",
        "${env:ProgramFiles(x86)}\ffmpeg\bin\ffplay.exe"
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    $found = Get-ChildItem -LiteralPath $env:LOCALAPPDATA -Filter 'ffplay.exe' -Recurse -Depth 4 -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($found) { return $found.FullName }
    return $null
}

function Find-LosslessScaling {
    foreach ($relative in @('Lossless Scaling\LosslessScaling.exe',
            'LosslessScaling\LosslessScaling.exe',
            'vendor\Lossless Scaling\LosslessScaling.exe',
            'bin\LosslessScaling.exe')) {
        $bundled = Join-Path $script:Root $relative
        if (Test-Path -LiteralPath $bundled) { return (Resolve-Path -LiteralPath $bundled).Path }
    }
    $candidates = New-Object System.Collections.ArrayList
    $keys = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    foreach ($k in Get-ItemProperty $keys -ErrorAction SilentlyContinue) {
        if ($k.DisplayName -like '*Lossless*' -and $k.InstallLocation) {
            [void]$candidates.Add((Join-Path $k.InstallLocation 'LosslessScaling.exe'))
        }
    }
    $libraries = New-Object System.Collections.ArrayList
    $steamPath = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    if ($steamPath) {
        [void]$libraries.Add($steamPath)
        $vdf = Join-Path $steamPath 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf) {
            foreach ($line in Get-Content -LiteralPath $vdf) {
                if ($line -match '"path"\s+"(.+?)"') { [void]$libraries.Add(($matches[1] -replace '\\\\', '\')) }
            }
        }
    }
    foreach ($lib in $libraries) {
        [void]$candidates.Add((Join-Path $lib 'steamapps\common\Lossless Scaling\LosslessScaling.exe'))
    }
    $appPathValue = (Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\App Paths\LosslessScaling.exe' -ErrorAction SilentlyContinue).'(default)'
    if ($appPathValue) { [void]$candidates.Add($appPathValue) }
    [void]$candidates.Add("$env:ProgramFiles\Lossless Scaling\LosslessScaling.exe")
    [void]$candidates.Add("${env:ProgramFiles(x86)}\Lossless Scaling\LosslessScaling.exe")

    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return (Resolve-Path -LiteralPath $candidate).Path }
    }

    # A freshly extracted copy usually lands in Downloads/Desktop/Documents.
    foreach ($userRoot in @((Join-Path $env:USERPROFILE 'Downloads'),
            (Join-Path $env:USERPROFILE 'Desktop'),
            (Join-Path $env:USERPROFILE 'Documents'))) {
        if (-not (Test-Path -LiteralPath $userRoot)) { continue }
        $loose = Get-ChildItem -LiteralPath $userRoot -Filter 'LosslessScaling.exe' -Recurse -Depth 3 -File -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($loose) { return $loose.FullName }
    }

    $shallow = Get-ChildItem -LiteralPath $script:Root -Filter 'LosslessScaling.exe' -Recurse -Depth 2 -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($shallow) { return $shallow.FullName }
    return $null
}

function Find-CaptureApp {
    $candidates = New-Object System.Collections.ArrayList
    $relative = @(
        'obs-studio\bin\64bit\obs64.exe',
        'Streamlabs OBS\Streamlabs OBS.exe',
        'Elgato\4KCaptureUtility\4KCaptureUtility.exe',
        'Elgato\GameCapture\GameCapture.exe',
        'AVerMedia\RECentral\RECentral.exe'
    )
    foreach ($root in @($env:ProgramFiles, ${env:ProgramFiles(x86)}, (Join-Path $env:LOCALAPPDATA 'Programs'))) {
        foreach ($rel in $relative) { [void]$candidates.Add((Join-Path $root $rel)) }
    }
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    return $null
}

function Get-CaptureDevices {
    $names = Get-PnpDevice -PresentOnly -Class Camera -ErrorAction SilentlyContinue |
        Where-Object { $_.Status -eq 'OK' } |
        Select-Object -ExpandProperty FriendlyName
    return @($names)
}

function Find-CaptureDevice {
    # @() matters: a one-item result would otherwise arrive as a string and $devices[0]
    # would be its first letter (a device called "S").
    $devices = @(Get-CaptureDevices)
    foreach ($device in $devices) {
        if ($device -notmatch 'virtual|camera app|snap camera|obs virtual|streamlabs') { return $device }
    }
    # A webcam or a virtual camera is a worse default than asking: Setup lists every device.
    return $null
}

function Get-LsSettings {
    $file = Join-Path $env:LOCALAPPDATA 'Lossless Scaling\Settings.xml'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    try { [xml]$xml = Get-Content -LiteralPath $file -Raw } catch { return $null }
    $profile = @($xml.Settings.GameProfiles.Profile) | Select-Object -First 1
    if (-not $profile) { return $null }
    [pscustomobject]@{
        File            = $file
        Profile         = [string]$profile.Title
        FrameGeneration = [string]$profile.FrameGeneration
        ScalingType     = [string]$profile.ScalingType
        CaptureApi      = [string]$profile.CaptureApi
        Multiplier      = [string]$profile.LSFG3Multiplier
        Target          = [string]$profile.LSFG3Target
        SyncMode        = [string]$profile.SyncMode
    }
}

function Test-BundledLs {
    $bundled = Join-Path $script:Root 'Lossless Scaling\LosslessScaling.exe'
    $ls = Resolve-AppPath ([string]$script:Cfg.losslessScalingPath)
    if (-not $ls -or -not (Test-Path -LiteralPath $bundled)) { return $false }
    try { return ([System.IO.Path]::GetFullPath($ls) -ieq [System.IO.Path]::GetFullPath($bundled)) }
    catch { return $false }
}

function Get-LsSettingsFile {
    return (Join-Path $env:LOCALAPPDATA 'Lossless Scaling\Settings.xml')
}

# This pre-installed build expects the Steam "installed" marker (the download ships
# the same fix as a .reg file). Setting it once keeps Lossless Scaling quiet.
function Test-LsSteamMarker {
    try {
        $value = (Get-ItemProperty -Path 'HKCU:\Software\Valve\Steam\Apps\993090' -Name 'Installed' -ErrorAction Stop).Installed
        return ([int]$value -eq 1)
    }
    catch { return $false }
}

function Invoke-LsRegistryFix {
    if (Test-LsSteamMarker) { return $false }
    try {
        New-Item -Path 'HKCU:\Software\Valve\Steam\Apps\993090' -Force -ErrorAction Stop | Out-Null
        New-ItemProperty -Path 'HKCU:\Software\Valve\Steam\Apps\993090' -Name 'Installed' -Value 1 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
        return $true
    }
    catch {
        Write-Log ('could not write the Lossless Scaling registry fix: ' + $_.Exception.Message)
        return $false
    }
}

# Turns Lossless Scaling's Default profile into the setup this app assumes: LSFG 3,
# fixed multiplier, target fps, fps counter on, and the same hotkey PLAY sends.
function Set-LsBoostSettings {
    $file = Get-LsSettingsFile
    if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) {
        throw 'Close Lossless Scaling first, then press Configure again.'
    }
    if (-not (Test-Path -LiteralPath $file)) { return 'start Lossless Scaling once, close it, then press Configure' }
    try { [xml]$xml = Get-Content -LiteralPath $file -Raw }
    catch { throw 'Lossless Scaling settings.xml could not be read.' }

    $profiles = @($xml.Settings.GameProfiles.Profile)
    $profile = @($profiles | Where-Object { [string]$_.Title -eq 'Default' }) | Select-Object -First 1
    if (-not $profile -and $profiles.Count -gt 0) { $profile = @($profiles)[0] }
    if (-not $profile) { return 'no profile in Lossless Scaling settings.xml' }

    $backup = $file + '.captureboost.bak'
    if (-not (Test-Path -LiteralPath $backup)) {
        Copy-Item -LiteralPath $file -Destination $backup -Force -ErrorAction SilentlyContinue
    }

    $preset = Get-ActivePreset
    $target = [int]$script:Cfg.targetFps
    $multiplier = 2
    $syncMode = 'VSYNC1'
    $mode1 = 'FIXED'
    $captureApi = 'WGC'
    $maxFrameLatency = 3
    $flowScale = 100
    if ($preset) {
        if ([int]$preset.targetFps -gt 0) { $target = [int]$preset.targetFps }
        if ([int]$preset.multiplier -ge 1) { $multiplier = [int]$preset.multiplier }
        if ([string]$preset.syncMode) { $syncMode = [string]$preset.syncMode }
        if ([string]$preset.mode1) { $mode1 = [string]$preset.mode1 }
        if ([string]$preset.captureApi) { $captureApi = [string]$preset.captureApi }
        if ([int]$preset.maxFrameLatency -ge 1) { $maxFrameLatency = [int]$preset.maxFrameLatency }
        if ([int]$preset.flowScale -ge 1) { $flowScale = [int]$preset.flowScale }
    }
    else {
        if ($target -le 0) { $target = 60 }
        $source = [int]$script:Cfg.sourceFps
        if ($source -gt 0) { $multiplier = [int][math]::Round($target / $source) }
        if ($multiplier -lt 1) { $multiplier = 1 }
    }

    $wanted = [ordered]@{
        'FrameGeneration' = 'LSFG3'
        'LSFG3Mode1'      = $mode1
        'LSFG3Multiplier' = [string]$multiplier
        'LSFG3Target'     = [string]$target
        'DrawFps'         = 'true'
        'CaptureApi'      = $captureApi
        'SyncMode'        = $syncMode
        'ClipCursor'      = 'true'
        'MaxFrameLatency' = [string]$maxFrameLatency
        'LSFGFlowScale'   = [string]$flowScale
    }
    foreach ($name in $wanted.Keys) {
        $node = $profile.SelectSingleNode($name)
        if (-not $node) { $node = $xml.CreateElement($name); [void]$profile.AppendChild($node) }
        $node.InnerText = [string]$wanted[$name]
    }

    # PLAY sends this key sequence, so Lossless Scaling has to listen for it.
    $hotkeyNode = $xml.Settings.SelectSingleNode('Hotkey')
    if ($hotkeyNode) { $hotkeyNode.InnerText = [string]$script:Cfg.hotkeyKey }
    $modifierNode = $xml.Settings.SelectSingleNode('HotkeyModifierKeys')
    if ($modifierNode) { $modifierNode.InnerText = 'Alt Control' }

    try { $xml.Save($file) }
    catch { throw ('Lossless Scaling settings.xml is read-only: ' + $_.Exception.Message) }
    return ('[' + (Get-PresetName) + '] LSFG 3 x' + $multiplier + ' -> ' + $target + ' fps, ' + $captureApi + ', ' +
        (Get-SyncText $syncMode) + ', hotkey ' + (Get-HotkeyText))
}

# "frame generation is not on" has to be its own predicate: mixing -not with -or
# inside an -and chain does not evaluate the way it reads in PowerShell.
function Test-LsFrameGenerationOff($state) {
    if (-not $state) { return $false }
    $value = [string]$state.FrameGeneration
    if (-not $value) { return $true }
    return ($value -eq 'Off')
}

function Get-LsReadyText {
    $ls = Resolve-AppPath ([string]$script:Cfg.losslessScalingPath)
    if (-not $ls -or -not (Test-Path -LiteralPath $ls)) { return 'not found - you get a clean 60 fps feed, no generated frames' }
    $where = 'installed'
    if (Test-BundledLs) { $where = 'bundled with this app' }
    $state = Get-LsSettings
    if (-not $state) { return ($where + ' - start it once, then press Configure') }
    if (Test-LsFrameGenerationOff $state) { return ($where + ' - frame generation is Off, press Configure') }
    return ($state.FrameGeneration + ' x' + $state.Multiplier + ' -> ' + $state.Target + ' fps (' + $where + ', ' + (Get-PresetName) + ')')
}

# ---------------------------------------------------------------- windows

function Get-WindowList {
    $procs = @{}
    foreach ($p in Get-Process -ErrorAction SilentlyContinue) { $procs[[int]$p.Id] = $p.ProcessName }

    $list = New-Object System.Collections.ArrayList
    $cb = [CapBoostNative+EnumWindowsProc] {
        param([IntPtr]$handle, [IntPtr]$param)
        if ([CapBoostNative]::IsWindowVisible($handle)) {
            $sb = New-Object System.Text.StringBuilder 512
            [void][CapBoostNative]::GetWindowTextW($handle, $sb, 512)
            $title = $sb.ToString().Trim()
            if ($title.Length -gt 0) {
                $classBuffer = New-Object System.Text.StringBuilder 256
                [void][CapBoostNative]::GetClassNameW($handle, $classBuffer, 256)
                $procId = [uint32]0
                [void][CapBoostNative]::GetWindowThreadProcessId($handle, [ref]$procId)
                $name = $procs[[int]$procId]
                if (-not $name) { $name = 'unknown' }
                $isSelf = ([int]$procId -eq [int]$script:SelfPid)
                $isShell = ($name -match '^(powershell|pwsh|conhost|WindowsTerminal)$')
                $isOurClient = ($title -eq 'Capture Boost' -or $title -eq 'Setup')
                if (-not $isSelf -and -not $isShell -and -not $isOurClient) {
                    [void]$list.Add([pscustomobject]@{
                            Handle  = $handle.ToInt64()
                            Process = $name
                            Title   = $title
                            Class   = $classBuffer.ToString()
                        })
                }
            }
        }
        return $true
    }
    [void][CapBoostNative]::EnumWindows($cb, [IntPtr]::Zero)
    return $list.ToArray()
}

function Test-UsableWindow([object]$window) {
    $bounds = Get-WindowBounds $window.Handle
    if (-not $bounds) { return $false }
    if ($bounds.Width -lt 640 -or $bounds.Height -lt 360) { return $false }
    if ($window.Class -eq '#32770') { return $false }          # standard dialog, e.g. an error box
    if ($window.Title -match '^(Error|Warning|Information)$') { return $false }
    return $true
}

function Test-CaptureWindow([object]$window) {
    foreach ($keyword in $script:Cfg.windowKeywords) {
        $k = [string]$keyword
        if ($k -and ($window.Title -like "*$k*" -or $window.Process -like "*$k*")) { return $true }
    }
    return $false
}

function Get-PickerWindows {
    $windows = Get-WindowList
    $capture = @($windows | Where-Object { (Test-CaptureWindow $_) -and (Test-UsableWindow $_) } | Sort-Object Process, Title)
    $rest = @($windows | Where-Object { -not ((Test-CaptureWindow $_) -and (Test-UsableWindow $_)) } | Sort-Object Process, Title)
    return @($capture) + @($rest)
}

function Find-PictureWindow {
    $windows = @(Get-WindowList | Where-Object { Test-UsableWindow $_ })
    $previewTitle = [string]$script:Cfg.previewTitle

    $ffplay = $windows | Where-Object { $_.Title -eq $previewTitle } | Select-Object -First 1
    if ($ffplay) { return $ffplay }

    $wanted = ([string]$script:Cfg.captureWindowTitle).Trim()
    if ($wanted.Length -gt 0) {
        $exact = $windows | Where-Object { $_.Title -eq $wanted } | Select-Object -First 1
        if ($exact) { return $exact }
        $partial = $windows | Where-Object { $_.Title -like "*$wanted*" } | Select-Object -First 1
        if ($partial) { return $partial }
    }
    foreach ($keyword in $script:Cfg.windowKeywords) {
        $k = [string]$keyword
        if (-not $k) { continue }
        $hit = $windows | Where-Object { $_.Title -like "*$k*" -or $_.Process -like "*$k*" } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

function Wait-PictureWindow {
    $deadline = (Get-Date).AddSeconds([int]$script:Cfg.waitForWindowSeconds)
    while ((Get-Date) -lt $deadline) {
        $window = Find-PictureWindow
        if ($window) { return $window }
        Start-Sleep -Milliseconds 400
    }
    return $null
}

function Focus-Window([int64]$handle) {
    $h = [IntPtr]$handle
    if ([CapBoostNative]::IsIconic($h)) { [void][CapBoostNative]::ShowWindow($h, 9) }
    $procId = [uint32]0
    $targetThread = [CapBoostNative]::GetWindowThreadProcessId($h, [ref]$procId)
    $currentThread = [CapBoostNative]::GetCurrentThreadId()
    [void][CapBoostNative]::AttachThreadInput($currentThread, $targetThread, $true)
    [void][CapBoostNative]::BringWindowToTop($h)
    [void][CapBoostNative]::SetForegroundWindow($h)
    [void][CapBoostNative]::SetActiveWindow($h)
    [void][CapBoostNative]::AttachThreadInput($currentThread, $targetThread, $false)
}

function Get-MonitorBounds([int64]$handle) {
    $monitor = [CapBoostNative]::MonitorFromWindow([IntPtr]$handle, 2)
    $info = New-Object CapBoostNative+MONITORINFO
    $info.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($info)
    if ([CapBoostNative]::GetMonitorInfoW($monitor, [ref]$info)) {
        return [pscustomobject]@{
            Left   = $info.rcMonitor.Left
            Top    = $info.rcMonitor.Top
            Width  = $info.rcMonitor.Right - $info.rcMonitor.Left
            Height = $info.rcMonitor.Bottom - $info.rcMonitor.Top
        }
    }
    return $null
}

function Get-WindowBounds([int64]$handle) {
    $rect = New-Object CapBoostNative+RECT
    if ([CapBoostNative]::GetWindowRect([IntPtr]$handle, [ref]$rect)) {
        return [pscustomobject]@{
            Left   = $rect.Left
            Top    = $rect.Top
            Width  = $rect.Right - $rect.Left
            Height = $rect.Bottom - $rect.Top
        }
    }
    return $null
}

function Test-Fullscreen([int64]$handle) {
    $window = Get-WindowBounds $handle
    $monitor = Get-MonitorBounds $handle
    if (-not $window -or -not $monitor) { return $false }
    return ($window.Width -ge ($monitor.Width - 4) -and $window.Height -ge ($monitor.Height - 4))
}

function Get-KeyCode([string]$key) {
    $k = $key.Trim().ToUpper()
    if ($k -match '^F([1-9]|1[0-2])$') { return [byte](0x70 + [int]$k.Substring(1) - 1) }
    if ($k.Length -eq 1 -and $k -match '^[A-Z0-9]$') { return [byte][char]$k }
    throw "Unsupported key '$key' - use A-Z, 0-9 or F1-F12."
}

function Send-Key([byte]$keyCode) {
    [CapBoostNative]::keybd_event($keyCode, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [CapBoostNative]::keybd_event($keyCode, 0, 2, [UIntPtr]::Zero)
}

function Send-BoostHotkey {
    $modifierCodes = @{ 'CTRL' = 0x11; 'ALT' = 0x12; 'SHIFT' = 0x10; 'WIN' = 0x5B }
    $codes = New-Object System.Collections.ArrayList
    foreach ($modifier in $script:Cfg.hotkeyModifiers) {
        $name = ([string]$modifier).Trim().ToUpper()
        if ($modifierCodes.ContainsKey($name)) { [void]$codes.Add([byte]$modifierCodes[$name]) }
    }
    $keyCode = Get-KeyCode ([string]$script:Cfg.hotkeyKey)
    foreach ($code in $codes) {
        [CapBoostNative]::keybd_event([byte]$code, 0, 0, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 60
    }
    [CapBoostNative]::keybd_event($keyCode, 0, 0, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 80
    [CapBoostNative]::keybd_event($keyCode, 0, 2, [UIntPtr]::Zero)
    Start-Sleep -Milliseconds 50
    $released = $codes.ToArray()
    [array]::Reverse($released)
    foreach ($code in $released) {
        [CapBoostNative]::keybd_event([byte]$code, 0, 2, [UIntPtr]::Zero)
        Start-Sleep -Milliseconds 50
    }
}

function Get-HotkeyText {
    return ((@($script:Cfg.hotkeyModifiers) -join '+') + '+' + [string]$script:Cfg.hotkeyKey)
}

function Move-LsOutputToPreview([int64]$previewHandle) {
    if (-not $script:Cfg.pinLosslessOutput) { return }
    Start-Sleep -Milliseconds 1200
    $monitor = Get-MonitorBounds $previewHandle
    if (-not $monitor) { return }
    $overlays = @(Get-WindowList | Where-Object { $_.Process -eq 'LosslessScaling' })
    foreach ($overlay in $overlays) {
        $bounds = Get-WindowBounds $overlay.Handle
        if (-not $bounds) { continue }
        if ($bounds.Width -lt ($monitor.Width * 0.5) -or $bounds.Height -lt ($monitor.Height * 0.5)) { continue }
        if ($bounds.Left -eq $monitor.Left -and $bounds.Top -eq $monitor.Top -and $bounds.Width -eq $monitor.Width) { continue }
        [void][CapBoostNative]::SetWindowPos([IntPtr]$overlay.Handle, [IntPtr]::Zero,
            $monitor.Left, $monitor.Top, $monitor.Width, $monitor.Height, 0x0040)
        Write-Log 'moved the Lossless Scaling output onto this screen'
        return
    }
}

# ---------------------------------------------------------------- fps tracker

function Update-CapturedFps([string]$logFile) {
    if (-not $logFile -or -not (Test-Path -LiteralPath $logFile)) { return $false }
    $text = Get-Content -LiteralPath $logFile -Raw -ErrorAction SilentlyContinue
    if (-not $text) { return $false }
    $match = [regex]::Match($text, ',\s*(?<fps>\d+(?:\.\d+)?)\s*fps,')
    if (-not $match.Success) { return $false }
    $value = [double]$match.Groups['fps'].Value
    if ($value -le 0) { return $false }
    $script:CardFps = $value
    if (-not $script:RealFpsMeasured) { $script:RealFps = $value }
    return $true
}

function Find-Ffmpeg {
    foreach ($relative in @('ffmpeg\bin\ffmpeg.exe', 'ffmpeg\ffmpeg.exe', 'ffmpeg.exe')) {
        $bundled = Join-Path $script:Root $relative
        if (Test-Path -LiteralPath $bundled) { return (Resolve-Path -LiteralPath $bundled).Path }
    }
    $command = Get-Command ffmpeg.exe -ErrorAction SilentlyContinue
    if ($command -and $command.Source) { return $command.Source }
    $candidates = @(
        (Join-Path $env:LOCALAPPDATA 'Programs\ffmpeg\ffmpeg.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links\ffmpeg.exe'),
        "$env:ProgramFiles\ffmpeg\bin\ffmpeg.exe",
        "${env:ProgramFiles(x86)}\ffmpeg\bin\ffmpeg.exe"
    )
    foreach ($candidate in $candidates) {
        if ($candidate -and (Test-Path -LiteralPath $candidate)) { return (Resolve-Path -LiteralPath $candidate).Path }
    }
    return $null
}

# The card always delivers its own rate (60), so a 30 fps game arrives as duplicated
# pairs. ffmpeg counts only the frames that really changed (mpdecimate), and that rate
# is the game's own frame rate. It has to run while nothing else holds the card, so PLAY
# does it just before the picture opens.
function Measure-RealFps {
    if (-not $script:Cfg.measureRealFps) { return $false }

    $ffmpeg = Resolve-AppPath ([string]$script:Cfg.ffmpegPath)
    if (-not $ffmpeg -or -not (Test-Path -LiteralPath $ffmpeg)) {
        $ffmpeg = Find-Ffmpeg
        if ($ffmpeg) { $script:Cfg.ffmpegPath = Get-StoredPath $ffmpeg; Save-Config }
    }
    if (-not $ffmpeg -or -not (Test-Path -LiteralPath $ffmpeg)) {
        Write-Log 'no ffmpeg.exe for the fps measurement - showing the card rate instead'
        return $false
    }

    $device = [string]$script:Cfg.captureDevice
    if (-not $device) { return $false }
    $seconds = [int]$script:Cfg.fpsProbeSeconds
    if ($seconds -lt 1) { $seconds = 2 }

    $log = Join-Path ([System.IO.Path]::GetTempPath()) 'captureboost-fps-probe.log'
    Remove-Item -LiteralPath $log -Force -ErrorAction SilentlyContinue

    $argumentLine = '-hide_banner -nostdin -f dshow -rtbufsize 32M -video_size ' +
    [int]$script:Cfg.captureWidth + 'x' + [int]$script:Cfg.captureHeight +
    ' -framerate ' + [int]$script:Cfg.captureFps +
    ' -i "video=' + $device + '" -t ' + $seconds +
    ' -an -vf "scale=160:-2,mpdecimate=hi=128:lo=32:frac=0.1" -f null -'

    try {
        $process = Start-Process -FilePath $ffmpeg -ArgumentList $argumentLine -RedirectStandardError $log -WindowStyle Hidden -PassThru
        [void]$process.WaitForExit(($seconds + 20) * 1000)
        if (-not $process.HasExited) { $process | Stop-Process -Force }
    }
    catch {
        Write-Log ('fps measurement could not start: ' + $_.Exception.Message)
        return $false
    }

    $output = Get-Content -LiteralPath $log -Raw -ErrorAction SilentlyContinue
    if (-not $output) { return $false }

    $frames = 0
    $frameMatches = [regex]::Matches($output, 'frame=\s*(\d+)')
    if ($frameMatches.Count -gt 0) { $frames = [int]$frameMatches[$frameMatches.Count - 1].Groups[1].Value }

    $elapsed = 0.0
    $timeMatches = [regex]::Matches($output, 'time=(\d+):(\d+):(\d+(?:\.\d+)?)')
    if ($timeMatches.Count -gt 0) {
        $last = $timeMatches[$timeMatches.Count - 1]
        $elapsed = [double]$last.Groups[1].Value * 3600 + [double]$last.Groups[2].Value * 60 + [double]$last.Groups[3].Value
    }
    if ($frames -lt 2 -or $elapsed -le 0) { return $false }

    $fps = [math]::Round($frames / $elapsed, 1)
    if ($fps -le 0) { return $false }

    $script:RealFps = $fps
    $script:RealFpsMeasured = $true
    return $true
}
function Get-DisplayRefreshRate {
    try {
        $rates = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction Stop |
            Where-Object { $_.CurrentRefreshRate -gt 0 } |
            Select-Object -ExpandProperty CurrentRefreshRate)
        if ($rates.Count -gt 0) { return [int](($rates | Measure-Object -Maximum).Maximum) }
    }
    catch { }
    return 60
}

# REAL is the game's own rate (distinct frames, see Measure-RealFps), not the card's 60.
# With VSync on, Lossless Scaling cannot output past the display refresh either, so GEN is
# what the screen really gets, not just the target.
function Get-BoostSnapshot {
    $card = [double]$script:CardFps
    if ($card -le 0) { $card = [double]$script:Cfg.captureFps }

    $real = [double]$script:RealFps
    $measured = [bool]$script:RealFpsMeasured
    if (-not $measured -or $real -le 0) { $real = $card }

    $on = $false
    $gen = $real
    $detail = 'frame generation off  -  ' + (Get-PresetName) + '  -  card ' + [math]::Round($card, 0) + ' fps'

    $state = Get-LsSettings
    if ($state -and -not (Test-LsFrameGenerationOff $state)) {
        $target = 0
        if (($state.Target -as [int])) { $target = [int]$state.Target }
        if ($target -le 0) {
            $multiplier = 2
            if (($state.Multiplier -as [int]) -and ([int]$state.Multiplier -ge 1)) { $multiplier = [int]$state.Multiplier }
            $target = [int][math]::Round($real * $multiplier)
        }

        if ($script:DisplayRefresh -le 0) { $script:DisplayRefresh = Get-DisplayRefreshRate }
        $refresh = [int]$script:DisplayRefresh
        $capped = (([string]$state.SyncMode -like 'VSYNC*') -and $refresh -gt 0 -and $target -gt $refresh)
        $gen = $target
        if ($capped) { $gen = $refresh }
        $on = $true
        $detail = (Get-PresetName) + '  -  card ' + [math]::Round($card, 0) + ' fps  -  target ' + $target
        if ($capped) { $detail = $detail + '  -  ' + $refresh + ' Hz caps it' }
    }

    if (-not $measured) { $detail = 'card rate only (game fps not measured)  -  ' + $detail }

    return [pscustomobject]@{
        Real = $real; Card = $card; Gen = [double]$gen; On = $on; Measured = $measured; Label = $detail
    }
}

function Update-FpsOverlay {
    if (-not $script:Overlay -or -not $script:OverlayReal) { return }
    $snapshot = Get-BoostSnapshot
    if ($snapshot.Measured) {
        $script:OverlayReal.Text = ('{0:0} fps' -f $snapshot.Real)
        $script:OverlayReal.ForeColor = [System.Drawing.Color]::FromArgb(235, 238, 242)
    }
    else {
        $script:OverlayReal.Text = ('{0:0} fps' -f $snapshot.Card)
        $script:OverlayReal.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 138)
    }
    $script:OverlayGen.Text = ('{0:0} fps' -f $snapshot.Gen)
    $script:OverlayState.Text = $snapshot.Label
    if ($snapshot.On) { $script:OverlayGen.ForeColor = [System.Drawing.Color]::FromArgb(62, 199, 106) }
    else { $script:OverlayGen.ForeColor = [System.Drawing.Color]::FromArgb(150, 156, 168) }
}

function Show-FpsOverlay {
    if ($script:Overlay) { return }
    if (-not $script:MainForm) { return }        # command-line modes have no window loop
    if (-not $script:Cfg.showFpsOverlay) { return }

    try {
        $form = New-Object System.Windows.Forms.Form
        $form.FormBorderStyle = 'None'
        $form.ShowInTaskbar = $false
        $form.TopMost = $true
        $form.BackColor = [System.Drawing.Color]::FromArgb(10, 11, 14)
        $form.Opacity = 0.82
        $form.ClientSize = New-Object System.Drawing.Size(320, 96)
        $form.StartPosition = 'Manual'

        $realCaption = New-Object System.Windows.Forms.Label
        $realCaption.Text = 'GAME (MEASURED)'
        $realCaption.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Bold)
        $realCaption.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 158)
        $realCaption.SetBounds(16, 10, 150, 14)
        $form.Controls.Add($realCaption)

        $script:OverlayReal = New-Object System.Windows.Forms.Label
        $script:OverlayReal.Text = '-- fps'
        $script:OverlayReal.Font = New-Object System.Drawing.Font('Segoe UI', 22, [System.Drawing.FontStyle]::Bold)
        $script:OverlayReal.ForeColor = [System.Drawing.Color]::FromArgb(235, 238, 242)
        $script:OverlayReal.SetBounds(14, 26, 146, 40)
        $form.Controls.Add($script:OverlayReal)

        $genCaption = New-Object System.Windows.Forms.Label
        $genCaption.Text = 'LSFG OUTPUT'
        $genCaption.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Bold)
        $genCaption.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 158)
        $genCaption.SetBounds(168, 10, 150, 14)
        $form.Controls.Add($genCaption)

        $script:OverlayGen = New-Object System.Windows.Forms.Label
        $script:OverlayGen.Text = '-- fps'
        $script:OverlayGen.Font = New-Object System.Drawing.Font('Segoe UI', 22, [System.Drawing.FontStyle]::Bold)
        $script:OverlayGen.ForeColor = [System.Drawing.Color]::FromArgb(62, 199, 106)
        $script:OverlayGen.SetBounds(166, 26, 150, 40)
        $form.Controls.Add($script:OverlayGen)

        $script:OverlayState = New-Object System.Windows.Forms.Label
        $script:OverlayState.Text = 'frame generation off'
        $script:OverlayState.Font = New-Object System.Drawing.Font('Segoe UI', 8)
        $script:OverlayState.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 158)
        $script:OverlayState.SetBounds(16, 70, 296, 16)
        $form.Controls.Add($script:OverlayState)

        $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        if ($script:PictureHandle -ne 0) {
            $monitor = Get-MonitorBounds $script:PictureHandle
            if ($monitor) {
                $area = New-Object System.Drawing.Rectangle $monitor.Left, $monitor.Top, $monitor.Width, $monitor.Height
            }
        }
        $form.Location = New-Object System.Drawing.Point (($area.Right - 320 - 24), ($area.Top + 24))

        $form.Show()
        $script:Overlay = $form

        $script:OverlayTimer = New-Object System.Windows.Forms.Timer
        $script:OverlayTimer.Interval = 1000
        $script:OverlayTimer.add_Tick({
                try {
                    Update-FpsOverlay
                    # Lossless Scaling's output is topmost too: keep the tracker above it.
                    if ($script:Overlay) {
                        [void][CapBoostNative]::SetWindowPos($script:Overlay.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0013)
                    }
                }
                catch { }
            })
        $script:OverlayTimer.Start()

        Update-FpsOverlay
        $snapshot = Get-BoostSnapshot
        Write-Log ('fps tracker: ' + [math]::Round($snapshot.Real, 0) + ' real -> ' + [math]::Round($snapshot.Gen, 0) + ' generated')
    }
    catch { Write-Log ('fps tracker could not be shown: ' + $_.Exception.Message) }
}

function Hide-FpsOverlay {
    if ($script:OverlayTimer) {
        try { $script:OverlayTimer.Stop(); $script:OverlayTimer.Dispose() } catch { }
        $script:OverlayTimer = $null
    }
    if ($script:Overlay) {
        try { $script:Overlay.Close(); $script:Overlay.Dispose() } catch { }
        $script:Overlay = $null
    }
    $script:OverlayReal = $null
    $script:OverlayGen = $null
    $script:OverlayState = $null
}

# ---------------------------------------------------------------- audio

function Get-DshowDevices {
    $ffmpeg = Resolve-AppPath ([string]$script:Cfg.ffmpegPath)
    if (-not $ffmpeg -or -not (Test-Path -LiteralPath $ffmpeg)) { $ffmpeg = Find-Ffmpeg }
    $empty = [pscustomobject]@{ Video = @(); Audio = @() }
    if (-not $ffmpeg -or -not (Test-Path -LiteralPath $ffmpeg)) { return $empty }

    $output = ''
    try {
        $info = New-Object System.Diagnostics.ProcessStartInfo
        $info.FileName = $ffmpeg
        $info.Arguments = '-hide_banner -list_devices true -f dshow -i dummy'
        $info.RedirectStandardError = $true
        $info.RedirectStandardOutput = $true
        $info.UseShellExecute = $false
        $info.CreateNoWindow = $true
        $process = [System.Diagnostics.Process]::Start($info)
        $output = $process.StandardError.ReadToEnd()
        [void]$process.WaitForExit(20000)
    }
    catch { return $empty }

    $video = New-Object System.Collections.ArrayList
    $audio = New-Object System.Collections.ArrayList
    foreach ($line in ($output -split "`r?`n")) {
        # .NET numbers unnamed groups before named ones, so both are named here.
        $match = [regex]::Match($line, '"(?<name>[^"]+)"\s+\((?<kind>video|audio)\)')
        if (-not $match.Success) { continue }
        $name = $match.Groups['name'].Value
        if ($match.Groups['kind'].Value -eq 'video') { [void]$video.Add($name) }
        else { [void]$audio.Add($name) }
    }
    return [pscustomobject]@{ Video = $video.ToArray(); Audio = $audio.ToArray() }
}

# The card's own audio line is the one that matches the video device name; without a
# match the first capture-ish device wins.
function Find-AudioDevice {
    $devices = Get-DshowDevices
    $audio = @($devices.Audio)
    if ($audio.Count -eq 0) { return $null }
    $configured = [string]$script:Cfg.audioDevice
    if ($configured -and ($audio -contains $configured)) { return $configured }
    $card = [string]$script:Cfg.captureDevice
    foreach ($name in $audio) {
        if ($card -and ($name -like ('*' + $card + '*') -or $card -like ('*' + $name + '*'))) { return $name }
    }
    foreach ($name in $audio) {
        if ($name -match 'capture|hdmi|usb|line') { return $name }
    }
    return $audio[0]
}

function Get-FfplayPid {
    $process = Get-Process ffplay -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($process) { return [int]$process.Id }
    return 0
}

function Get-AudioState {
    $state = [pscustomobject]@{
        Running = $false
        Volume  = [double]$script:Cfg.audioVolume
        Muted   = $false
        Device  = [string]$script:Cfg.audioDevice
    }
    $ffplayId = Get-FfplayPid
    if ($ffplayId -le 0) { return $state }
    $state.Running = $true
    try {
        if ([CapBoostAudio]::HasSession($ffplayId)) {
            $state.Volume = [math]::Round([double][CapBoostAudio]::GetVolume($ffplayId) * 100, 0)
            $state.Muted = [bool][CapBoostAudio]::GetMute($ffplayId)
        }
    }
    catch { }
    return $state
}

function Set-AudioVolume([int]$percent) {
    if ($percent -lt 0) { $percent = 0 }
    if ($percent -gt 100) { $percent = 100 }
    $script:Cfg.audioVolume = $percent
    Save-Config
    $ffplayId = Get-FfplayPid
    if ($ffplayId -le 0) { return $false }
    try { return [bool][CapBoostAudio]::SetVolume($ffplayId, [float]($percent / 100.0)) }
    catch { return $false }
}

function Set-AudioMute([bool]$mute) {
    $ffplayId = Get-FfplayPid
    if ($ffplayId -le 0) { return $false }
    try { return [bool][CapBoostAudio]::SetMute($ffplayId, $mute) }
    catch { return $false }
}

function Update-AudioBar {
    if (-not $script:AudioBar -or -not $script:AudioSlider) { return }
    $state = Get-AudioState
    $script:AudioSliderBusy = $true
    try { $script:AudioSlider.Value = [int][math]::Min([math]::Max($state.Volume, 0), 100) }
    finally { $script:AudioSliderBusy = $false }
    if ($state.Muted) { $script:AudioVolumeLabel.Text = 'MUTED' }
    else { $script:AudioVolumeLabel.Text = [string][int]$state.Volume + '%' }
    if ($state.Muted) { $script:AudioMuteButton.Text = 'UNMUTE' } else { $script:AudioMuteButton.Text = 'MUTE' }
    if ($state.Running) { $script:AudioCaption.Text = 'card audio: ' + $state.Device }
    else { $script:AudioCaption.Text = 'picture is closed - press PLAY' }
    $script:AudioSlider.Enabled = $state.Running
    $script:AudioMuteButton.Enabled = $state.Running
}

# The audio bar: one small always-on-top panel, opened by the global hotkey (Ctrl+Alt+A by
# default) or from Tools. It sets ffplay's own volume through Windows' audio session, so the
# PC volume and other apps are not touched.
function Show-AudioBar {
    if ($script:AudioBar) {
        $script:AudioBar.TopMost = $true
        $script:AudioBar.BringToFront()
        [void][CapBoostNative]::SetWindowPos($script:AudioBar.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0013)
        Update-AudioBar
        return
    }
    try {
        $form = New-Object System.Windows.Forms.Form
        $form.FormBorderStyle = 'None'
        $form.ShowInTaskbar = $false
        $form.TopMost = $true
        $form.BackColor = [System.Drawing.Color]::FromArgb(10, 11, 14)
        $form.Opacity = 0.92
        $form.ClientSize = New-Object System.Drawing.Size(360, 154)
        $form.StartPosition = 'Manual'
        $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

        $caption = New-Object System.Windows.Forms.Label
        $caption.Text = 'AUDIO'
        $caption.Font = New-Object System.Drawing.Font('Segoe UI', 8, [System.Drawing.FontStyle]::Bold)
        $caption.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 158)
        $caption.SetBounds(16, 12, 140, 16)
        $form.Controls.Add($caption)

        $close = New-Object System.Windows.Forms.Label
        $close.Text = 'x'
        $close.Font = New-Object System.Drawing.Font('Segoe UI', 11, [System.Drawing.FontStyle]::Bold)
        $close.ForeColor = [System.Drawing.Color]::FromArgb(150, 156, 168)
        $close.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
        $close.SetBounds(328, 8, 22, 22)
        $close.Cursor = 'Hand'
        $form.Controls.Add($close)

        $script:AudioVolumeLabel = New-Object System.Windows.Forms.Label
        $script:AudioVolumeLabel.Text = '100%'
        $script:AudioVolumeLabel.Font = New-Object System.Drawing.Font('Segoe UI', 22, [System.Drawing.FontStyle]::Bold)
        $script:AudioVolumeLabel.ForeColor = [System.Drawing.Color]::FromArgb(235, 238, 242)
        $script:AudioVolumeLabel.SetBounds(14, 30, 150, 40)
        $form.Controls.Add($script:AudioVolumeLabel)

        $script:AudioMuteButton = New-Object System.Windows.Forms.Button
        $script:AudioMuteButton.Text = 'MUTE'
        $script:AudioMuteButton.SetBounds(250, 38, 94, 30)
        $script:AudioMuteButton.FlatStyle = 'Flat'
        $script:AudioMuteButton.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(58, 62, 72)
        $script:AudioMuteButton.BackColor = [System.Drawing.Color]::FromArgb(36, 38, 45)
        $script:AudioMuteButton.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
        $script:AudioMuteButton.Cursor = 'Hand'
        $form.Controls.Add($script:AudioMuteButton)

        $script:AudioSlider = New-Object System.Windows.Forms.TrackBar
        $script:AudioSlider.Minimum = 0
        $script:AudioSlider.Maximum = 100
        $script:AudioSlider.TickFrequency = 10
        $script:AudioSlider.SmallChange = 1
        $script:AudioSlider.LargeChange = 10
        $script:AudioSlider.SetBounds(12, 72, 336, 42)
        $form.Controls.Add($script:AudioSlider)

        $script:AudioCaption = New-Object System.Windows.Forms.Label
        $script:AudioCaption.Text = 'card audio'
        $script:AudioCaption.Font = New-Object System.Drawing.Font('Segoe UI', 7.5)
        $script:AudioCaption.ForeColor = [System.Drawing.Color]::FromArgb(140, 146, 158)
        $script:AudioCaption.SetBounds(16, 122, 330, 16)
        $form.Controls.Add($script:AudioCaption)

        $area = [System.Windows.Forms.Screen]::PrimaryScreen.Bounds
        if ($script:PictureHandle -ne 0) {
            $monitor = Get-MonitorBounds $script:PictureHandle
            if ($monitor) { $area = New-Object System.Drawing.Rectangle $monitor.Left, $monitor.Top, $monitor.Width, $monitor.Height }
        }
        $form.Location = New-Object System.Drawing.Point (($area.Right - 360 - 24), ($area.Bottom - 154 - 24))

        $script:AudioSlider.add_Scroll({
                if ($script:AudioSliderBusy) { return }
                try {
                    $value = [int]$script:AudioSlider.Value
                    $script:AudioVolumeLabel.Text = [string]$value + '%'
                    [void](Set-AudioVolume $value)
                }
                catch { }
            })
        $script:AudioMuteButton.add_Click({
                try {
                    $state = Get-AudioState
                    [void](Set-AudioMute (-not $state.Muted))
                    Start-Sleep -Milliseconds 120
                    Update-AudioBar
                }
                catch { }
            })
        $close.add_Click({ Hide-AudioBar })
        $form.add_FormClosed({ $script:AudioBar = $null })

        $form.Show()
        $script:AudioBar = $form

        $script:AudioBarTimer = New-Object System.Windows.Forms.Timer
        $script:AudioBarTimer.Interval = 1000
        $script:AudioBarTimer.add_Tick({
                try {
                    Update-AudioBar
                    if ($script:AudioBar) {
                        [void][CapBoostNative]::SetWindowPos($script:AudioBar.Handle, [IntPtr](-1), 0, 0, 0, 0, 0x0013)
                    }
                }
                catch { }
            })
        $script:AudioBarTimer.Start()
        Update-AudioBar
    }
    catch { Write-Log ('audio bar could not be shown: ' + $_.Exception.Message) }
}

function Hide-AudioBar {
    if ($script:AudioBarTimer) {
        try { $script:AudioBarTimer.Stop(); $script:AudioBarTimer.Dispose() } catch { }
        $script:AudioBarTimer = $null
    }
    if ($script:AudioBar) {
        try { $script:AudioBar.Close(); $script:AudioBar.Dispose() } catch { }
        $script:AudioBar = $null
    }
    $script:AudioVolumeLabel = $null
    $script:AudioSlider = $null
    $script:AudioMuteButton = $null
    $script:AudioCaption = $null
}

function Toggle-AudioBar {
    if ($script:AudioBar) { Hide-AudioBar } else { Show-AudioBar }
}

function Get-HotkeyModifierMask($modifiers) {
    $mask = 0
    foreach ($modifier in @($modifiers)) {
        switch (([string]$modifier).ToUpper()) {
            'CTRL' { $mask = $mask -bor 2 }
            'ALT' { $mask = $mask -bor 1 }
            'SHIFT' { $mask = $mask -bor 4 }
            'WIN' { $mask = $mask -bor 8 }
        }
    }
    return $mask
}

function Get-AudioHotkeyText {
    return ((@($script:Cfg.audioHotkeyModifiers) -join '+') + '+' + [string]$script:Cfg.audioHotkeyKey)
}

function Register-AudioHotkey {
    if (-not $script:MainForm) { return }
    try {
        if (-not $script:HotkeyWindow) {
            $script:HotkeyWindow = New-Object CapBoostHotkeyWindow
            $script:HotkeyWindow.add_HotkeyPressed({ try { Toggle-AudioBar } catch { } })
        }
        try { $script:HotkeyWindow.Unregister(1) } catch { }
        $mask = Get-HotkeyModifierMask $script:Cfg.audioHotkeyModifiers
        $key = Get-KeyCode ([string]$script:Cfg.audioHotkeyKey)
        if ($script:HotkeyWindow.Register(1, [uint32]$mask, [uint32]$key)) {
            Write-Log ('audio bar hotkey: ' + (Get-AudioHotkeyText))
        }
        else {
            Write-Log ('the hotkey ' + (Get-AudioHotkeyText) + ' is taken by another app - use Tools > Audio bar')
        }
    }
    catch { Write-Log ('audio hotkey not registered: ' + $_.Exception.Message) }
}

# ---------------------------------------------------------------- logging

function Write-Log([string]$message) {
    $line = (Get-Date).ToString('HH:mm:ss') + '  ' + $message
    if ($script:LogBox) {
        $script:LogBox.AppendText($line + "`r`n")
        $script:LogBox.SelectionStart = $script:LogBox.TextLength
        $script:LogBox.ScrollToCaret()
        [System.Windows.Forms.Application]::DoEvents()
    }
    else {
        Write-Output $line
    }
}

function Set-Status([string]$text) {
    if ($script:StatusLabel) {
        $script:StatusLabel.Text = $text
        [System.Windows.Forms.Application]::DoEvents()
    }
}

# ---------------------------------------------------------------- actions

function Start-FfplayPreview {
    $ffplay = Resolve-AppPath ([string]$script:Cfg.ffplayPath)
    if (-not $ffplay -or -not (Test-Path -LiteralPath $ffplay)) { return $false }

    $device = [string]$script:Cfg.captureDevice
    if (-not $device) {
        $device = Find-CaptureDevice
        if ($device) { $script:Cfg.captureDevice = $device; Save-Config }
    }
    if (-not $device) { throw 'No capture device found. Plug the card in, then press PLAY again.' }

    Get-Process ffplay -ErrorAction SilentlyContinue | Stop-Process -Force

    $width = [int]$script:Cfg.captureWidth
    $height = [int]$script:Cfg.captureHeight
    $fps = [int]$script:Cfg.captureFps
    $title = [string]$script:Cfg.previewTitle

    # The card's audio travels in the same DirectShow input as its video.
    $audioDevice = $null
    if ($script:Cfg.playAudio) {
        $audioDevice = Find-AudioDevice
        if ($audioDevice) {
            if ([string]$script:Cfg.audioDevice -ne $audioDevice) { $script:Cfg.audioDevice = $audioDevice; Save-Config }
            Write-Log ('audio: ' + $audioDevice)
        }
        else { Write-Log 'the capture card offered no audio device - picture without sound' }
    }

    $inputSpec = 'video=' + $device
    if ($audioDevice) { $inputSpec = $inputSpec + ':audio=' + $audioDevice }
    $audioSwitch = '-an'
    if ($audioDevice) { $audioSwitch = '-volume ' + [int]$script:Cfg.audioVolume }

    $argumentLine = '-f dshow -video_size ' + $width + 'x' + $height + ' -framerate ' + $fps +
        ' -i "' + $inputSpec + '" ' + $audioSwitch + ' -fs -noborder -fflags nobuffer -flags low_delay' +
        ' -probesize 32 -analyzeduration 0 -framedrop -window_title "' + $title + '"'

    # ffplay names the stream's real frame rate on stderr; keep it so the fps tracker
    # can show what the card actually delivers.
    $script:FfplayLog = Join-Path ([System.IO.Path]::GetTempPath()) 'captureboost-ffplay.log'
    Remove-Item -LiteralPath $script:FfplayLog -Force -ErrorAction SilentlyContinue

    Write-Log ('picture: ffplay ' + $width + 'x' + $height + '@' + $fps + ' from "' + $device + '"')
    Start-Process -FilePath $ffplay -ArgumentList $argumentLine -RedirectStandardError $script:FfplayLog | Out-Null
    Start-Sleep -Milliseconds 1500
    if (Update-CapturedFps $script:FfplayLog) { Write-Log ('capture stream: ' + $script:CardFps + ' fps from the card') }
    else { Write-Log ('capture stream rate not reported - using ' + $script:Cfg.captureFps + ' fps') }

    if ($audioDevice) {
        $streamInfo = Get-Content -LiteralPath $script:FfplayLog -Raw -ErrorAction SilentlyContinue
        $audioLine = [regex]::Match([string]$streamInfo, 'Stream #\d+:\d+[^\r\n]*Audio:[^\r\n]*')
        if ($audioLine.Success) { Write-Log ('audio stream: ' + $audioLine.Value.Trim()) }
        $ffplayId = Get-FfplayPid
        if ($ffplayId -gt 0) {
            try {
                if ([CapBoostAudio]::HasSession($ffplayId)) {
                    [void][CapBoostAudio]::SetVolume($ffplayId, [float]([int]$script:Cfg.audioVolume / 100.0))
                    Write-Log ('audio out: ' + $script:Cfg.audioVolume + '% (' + (Get-AudioHotkeyText) + ' for the audio bar)')
                }
                else { Write-Log 'audio: ffplay has not opened a Windows audio session yet' }
            }
            catch { }
        }
    }
    return $true
}

function Invoke-Boost {
    # PLAY twice must not toggle frame generation off: the second press restarts cleanly.
    if ($script:Boosting) {
        Write-Log 'already playing - stopping first'
        Invoke-Stop
        Start-Sleep -Milliseconds 500
    }

    $ls = Resolve-AppPath ([string]$script:Cfg.losslessScalingPath)
    if (-not $ls -or -not (Test-Path -LiteralPath $ls)) {
        $found = Find-LosslessScaling
        if ($found) { $script:Cfg.losslessScalingPath = Get-StoredPath $found; Save-Config; $ls = $found }
    }
    $haveLs = ($ls -and (Test-Path -LiteralPath $ls))

    Get-Process ffplay -ErrorAction SilentlyContinue | Stop-Process -Force
    Start-Sleep -Milliseconds 400
    $script:RealFpsMeasured = $false
    Set-Status 'Measuring the game frame rate...'
    if (Measure-RealFps) { Write-Log ('game frame rate: ' + $script:RealFps + ' fps (distinct frames from the card)') }
    Set-Status 'Opening the capture card...'
    $startedFfplay = Start-FfplayPreview
    if (-not $startedFfplay) {
        $captureApp = Resolve-AppPath ([string]$script:Cfg.captureAppPath)
        if ($script:Cfg.startCaptureApp -and $captureApp -and (Test-Path -LiteralPath $captureApp)) {
            $appName = [System.IO.Path]::GetFileNameWithoutExtension($captureApp)
            if (-not (Get-Process -Name $appName -ErrorAction SilentlyContinue)) {
                Write-Log ('opening ' + [System.IO.Path]::GetFileName($captureApp))
                Start-Process -FilePath $captureApp
                Start-Sleep -Milliseconds 2500
            }
        }
    }

    $window = Wait-PictureWindow
    if (-not $window) {
        throw 'No picture window appeared. If your capture app opened an error box, that app is broken - see Diagnose.'
    }
    Write-Log ('picture window: "' + $window.Title + '" (' + $window.Process + ') ' + (Get-WindowBounds $window.Handle).Width + 'x' + (Get-WindowBounds $window.Handle).Height)
    $script:PictureHandle = $window.Handle

    Focus-Window $window.Handle
    Start-Sleep -Milliseconds 350

    if (-not $startedFfplay) {
        if ($script:Cfg.fullscreenKey) {
            Send-Key (Get-KeyCode ([string]$script:Cfg.fullscreenKey))
            Start-Sleep -Milliseconds 700
        }
        if (-not (Test-Fullscreen $window.Handle)) {
            if ($script:Cfg.maximizePreview) { [void][CapBoostNative]::ShowWindow([IntPtr]$window.Handle, 3) }
            Start-Sleep -Milliseconds 500
        }
        if (Test-Fullscreen $window.Handle) { Write-Log 'picture is fullscreen' }
        else { Write-Log 'picture is running windowed' }
    }

    if ($haveLs) {
        if (-not (Get-Process LosslessScaling -ErrorAction SilentlyContinue)) {
            if (Test-BundledLs -and (Invoke-LsRegistryFix)) { Write-Log 'applied the bundled Lossless Scaling registry fix' }
            try { Write-Log ('preset: ' + (Set-LsBoostSettings)) }
            catch { Write-Log ('could not write the boost preset: ' + $_.Exception.Message) }
            Write-Log 'starting Lossless Scaling'
            Start-Process -FilePath $ls
            Start-Sleep -Milliseconds ([int]$script:Cfg.lsWarmupMs)
        }
        else {
            Write-Log 'Lossless Scaling is already running - close it, then press PLAY to apply the preset'
        }
        Focus-Window $window.Handle
        Start-Sleep -Milliseconds ([int]$script:Cfg.hotkeyDelayMs)
        Write-Log ('frame generation on (' + (Get-HotkeyText) + ')')
        Send-BoostHotkey
        Move-LsOutputToPreview $window.Handle
        Set-Status 'Playing with generated frames. STOP to close.'
    }
    else {
        Write-Log 'Lossless Scaling is not installed - playing the raw feed'
        Set-Status 'Raw feed. Install Lossless Scaling for generated frames.'
    }

    Show-FpsOverlay
    $script:Boosting = $true
    $snapshot = Get-BoostSnapshot
    Write-Log ('fps: ' + [math]::Round($snapshot.Real, 0) + ' real -> ' + [math]::Round($snapshot.Gen, 0) + ' generated (' + $snapshot.Label + ')')

    if ($script:Cfg.minimizeWhilePlaying -and $script:MainForm) {
        $script:MainForm.WindowState = 'Minimized'
        Write-Log 'client minimized - Alt+Tab back to press STOP'
    }
}

# STOP always ends in the same clean state: overlay gone, frame generation off, picture
# closed, and Lossless Scaling too when the menu asks for that.
function Invoke-Stop {
    Hide-FpsOverlay
    $script:Boosting = $false
    if ($script:MainForm) { $script:MainForm.WindowState = 'Normal' }
    $did = $false

    if (Get-Process LosslessScaling -ErrorAction SilentlyContinue) {
        $window = Find-PictureWindow
        if (-not $window) {
            # the picture may already be gone; send the hotkey to LS's own window instead
            $window = @(Get-WindowList | Where-Object { $_.Process -eq 'LosslessScaling' }) | Select-Object -First 1
        }
        if ($window) {
            Focus-Window $window.Handle
            Start-Sleep -Milliseconds 400
            Send-BoostHotkey
            Write-Log ('frame generation off (' + (Get-HotkeyText) + ')')
            $did = $true
        }
        if ($script:Cfg.closeLosslessScalingOnStop) {
            Get-Process LosslessScaling -ErrorAction SilentlyContinue | Stop-Process -Force
            Write-Log 'closed Lossless Scaling'
            $did = $true
        }
    }

    $ffplay = Get-Process ffplay -ErrorAction SilentlyContinue
    if ($ffplay) {
        $ffplay | Stop-Process -Force
        Write-Log 'closed the picture'
        $did = $true
    }

    $script:PictureHandle = 0
    $script:RealFpsMeasured = $false
    $script:RealFps = 0
    $script:CardFps = 0
    if ($did) { Set-Status 'Stopped - picture closed, frame generation off.' }
    else { Set-Status 'Nothing was running.'; Write-Log 'nothing was running' }
    Update-MainStatus
}

function Invoke-Setup {
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('Capture Boost setup')

    $ffplay = Find-Ffplay
    if ($ffplay) { $script:Cfg.ffplayPath = Get-StoredPath $ffplay; [void]$lines.Add('ffplay           : ' + $script:Cfg.ffplayPath) }
    else { [void]$lines.Add('ffplay           : not found (picture falls back to your capture app)') }

    $device = Find-CaptureDevice
    if ($device) { $script:Cfg.captureDevice = $device; [void]$lines.Add('Capture device   : ' + $device) }
    else { [void]$lines.Add('Capture device   : none found') }

    $ls = Find-LosslessScaling
    if ($ls) { $script:Cfg.losslessScalingPath = Get-StoredPath $ls; [void]$lines.Add('Lossless Scaling : ' + $script:Cfg.losslessScalingPath) }
    else { [void]$lines.Add('Lossless Scaling : not found') }
    [void]$lines.Add('LS in this folder : ' + (Test-Path -LiteralPath (Join-Path $script:Root 'Lossless Scaling\LosslessScaling.exe')) +
        ' | registry fix: ' + (Test-LsSteamMarker))

    $captureApp = Find-CaptureApp
    if ($captureApp) { $script:Cfg.captureAppPath = $captureApp; [void]$lines.Add('Capture app      : ' + $captureApp) }

    Save-Config
    [void]$lines.Add('Config file      : ' + $script:CfgPath)
    [void]$lines.Add('Frames           : ' + (Get-LsReadyText))
    return ($lines -join "`r`n")
}

function Get-Diagnostics {
    $lines = New-Object System.Collections.ArrayList
    [void]$lines.Add('Capture Boost diagnostics')
    [void]$lines.Add('')
    [void]$lines.Add('App folder          : ' + $script:Root)
    [void]$lines.Add('Config file         : ' + $script:CfgPath)
    [void]$lines.Add('ffplay              : ' + $script:Cfg.ffplayPath)
    [void]$lines.Add('ffmpeg (fps probe)  : ' + $script:Cfg.ffmpegPath)
    [void]$lines.Add('Capture device      : ' + $script:Cfg.captureDevice)
    [void]$lines.Add('Devices on this PC  : ' + ((Get-CaptureDevices) -join ', '))
    [void]$lines.Add('Capture size / fps  : ' + $script:Cfg.captureWidth + 'x' + $script:Cfg.captureHeight + ' @ ' + $script:Cfg.captureFps)
    [void]$lines.Add('Fallback capture app: ' + $script:Cfg.captureAppPath)
    [void]$lines.Add('Lossless Scaling    : ' + $script:Cfg.losslessScalingPath)
    [void]$lines.Add('LS from this folder : ' + (Test-BundledLs))
    [void]$lines.Add('LS registry fix     : ' + (Test-LsSteamMarker))
    [void]$lines.Add('LS running          : ' + [bool](Get-Process LosslessScaling -ErrorAction SilentlyContinue))
    [void]$lines.Add('ffplay running      : ' + [bool](Get-Process ffplay -ErrorAction SilentlyContinue))
    $state = Get-LsSettings
    if ($state) {
        [void]$lines.Add('LS profile          : ' + $state.Profile)
        [void]$lines.Add('Frame generation    : ' + $state.FrameGeneration)
        [void]$lines.Add('Multiplier / target : x' + $state.Multiplier + ' -> ' + $state.Target)
        [void]$lines.Add('Capture API / sync  : ' + $state.CaptureApi + ' / ' + $state.SyncMode)
    }
    [void]$lines.Add('Hotkey              : ' + (Get-HotkeyText))
    [void]$lines.Add('Boost target        : ' + $script:Cfg.sourceFps + ' -> ' + $script:Cfg.targetFps + ' fps')
    [void]$lines.Add('Boost preset        : ' + (Get-PresetName) + ' of ' + ((@(Get-Presets) | ForEach-Object { [string]$_.name }) -join ', '))
    $snapshot = Get-BoostSnapshot
    [void]$lines.Add('FPS tracker         : ' + [bool]$script:Cfg.showFpsOverlay + ' | game ' + [math]::Round($snapshot.Real, 0) + ' fps -> ' + [math]::Round($snapshot.Gen, 0) + ' fps out | measured ' + [bool]$snapshot.Measured)
    [void]$lines.Add('Audio out           : ' + [bool]$script:Cfg.playAudio + ' | device: ' + [string]$script:Cfg.audioDevice + ' | volume ' + $script:Cfg.audioVolume + '% | hotkey ' + (Get-AudioHotkeyText))
    [void]$lines.Add('Audio devices       : ' + (((Get-DshowDevices).Audio) -join ', '))
    [void]$lines.Add('Display refresh     : ' + (Get-DisplayRefreshRate) + ' Hz (VSync output stops there)')
    [void]$lines.Add('')
    [void]$lines.Add('Windows that could be the picture:')
    $candidates = @(Get-WindowList | Where-Object { (Test-CaptureWindow $_) -and (Test-UsableWindow $_) })
    if ($candidates.Count -eq 0) { [void]$lines.Add('  (none open)') }
    else { foreach ($w in $candidates) { [void]$lines.Add('  ' + $w.Title + '   [' + $w.Process + ']') } }
    return ($lines -join "`r`n")
}

# ---------------------------------------------------------------- ui

function Update-MainStatus {
    if (-not $script:StatusLabel) { return }
    $device = [string]$script:Cfg.captureDevice
    if (-not $device) { $device = Find-CaptureDevice }
    if ($device) { $script:LblCard.Text = 'Card: ' + $device }
    else { $script:LblCard.Text = 'Card: nothing detected - plug the capture card in' }
    $script:LblLs.Text = 'Frames: ' + (Get-LsReadyText)
}

function Update-MultiplierText {
    if (-not $script:LblMultiplier) { return }
    $source = [double]$script:NumSource.Value
    $target = [double]$script:NumTarget.Value
    $multiplier = 0
    if ($source -gt 0) { $multiplier = [math]::Round($target / $source, 2) }
    $script:LblMultiplier.Text = '= x' + $multiplier
}

function Fill-DeviceList {
    if (-not $script:CmbDevice) { return }
    $script:CmbDevice.Items.Clear()
    foreach ($device in (Get-CaptureDevices)) { [void]$script:CmbDevice.Items.Add($device) }
    if ($script:CmbDevice.Items.Count -gt 0 -and -not ([string]$script:Cfg.captureDevice)) {
        $script:CmbDevice.SelectedIndex = 0
    }
}

function Apply-SetupFields {
    $script:CmbDevice.Text = [string]$script:Cfg.captureDevice
    $script:TxtFfplay.Text = [string]$script:Cfg.ffplayPath
    $script:TxtLs.Text = [string]$script:Cfg.losslessScalingPath
    $script:NumSource.Value = [decimal][math]::Min([math]::Max([int]$script:Cfg.sourceFps, 15), 144)
    $script:NumTarget.Value = [decimal][math]::Min([math]::Max([int]$script:Cfg.targetFps, 30), 240)
    $script:ChkPin.Checked = [bool]$script:Cfg.pinLosslessOutput
    $script:ChkMinimize.Checked = [bool]$script:Cfg.minimizeWhilePlaying
    $script:ChkOverlay.Checked = [bool]$script:Cfg.showFpsOverlay
    if ($script:ChkAudio) { $script:ChkAudio.Checked = [bool]$script:Cfg.playAudio }
    Fill-AudioDeviceList
    if ($script:BtnHotkey) { $script:BtnHotkey.Text = 'Audio bar hotkey: ' + (Get-AudioHotkeyText) }
    $script:LsStateLabel.Text = Get-LsReadyText
    Update-MultiplierText
}

function Collect-SetupFields {
    $script:Cfg.captureDevice = ([string]$script:CmbDevice.Text).Trim()
    $script:Cfg.ffplayPath = ([string]$script:TxtFfplay.Text).Trim()
    $script:Cfg.losslessScalingPath = ([string]$script:TxtLs.Text).Trim()
    $script:Cfg.sourceFps = [int]$script:NumSource.Value
    $script:Cfg.targetFps = [int]$script:NumTarget.Value
    $script:Cfg.pinLosslessOutput = [bool]$script:ChkPin.Checked
    $script:Cfg.minimizeWhilePlaying = [bool]$script:ChkMinimize.Checked
    $script:Cfg.showFpsOverlay = [bool]$script:ChkOverlay.Checked
    if ($script:ChkAudio) { $script:Cfg.playAudio = [bool]$script:ChkAudio.Checked }
    if ($script:CmbAudio) { $script:Cfg.audioDevice = ([string]$script:CmbAudio.Text).Trim() }
    Save-Config

    # Hands the numbers over to a preset when they match one, so Configure still writes
    # a complete setup; otherwise the app keeps them as "custom" (VSync 1, no preset).
    $preset = Get-ActivePreset
    if ($preset) {
        if ([int]$preset.targetFps -ne [int]$script:Cfg.targetFps -or [int]$preset.sourceFps -ne [int]$script:Cfg.sourceFps) {
            $script:Cfg.activePreset = 'custom'
            Save-Config
        }
    }
    Fill-PresetList
    return $true
}

function Fill-AudioDeviceList {
    if (-not $script:CmbAudio) { return }
    $script:CmbAudio.Items.Clear()
    foreach ($device in @((Get-DshowDevices).Audio)) { [void]$script:CmbAudio.Items.Add($device) }
    $wanted = [string]$script:Cfg.audioDevice
    if ($wanted) { $script:CmbAudio.Text = $wanted }
    elseif ($script:CmbAudio.Items.Count -gt 0) { $script:CmbAudio.SelectedIndex = 0 }
}

# Press the combination you want; Windows only delivers Fn combinations that the keyboard
# itself turns into a normal key, so anything it cannot see falls back to Ctrl+Alt+A.
function Read-HotkeyCombo {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Audio bar hotkey'
    $form.ClientSize = New-Object System.Drawing.Size(440, 160)
    $form.StartPosition = 'CenterParent'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox = $false
    $form.MinimizeBox = $false
    $form.KeyPreview = $true
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'Press the combination now (letters, digits or F1-F12 with any modifiers).'
    $hint.SetBounds(14, 14, 410, 20)
    $form.Controls.Add($hint)

    $value = New-Object System.Windows.Forms.Label
    $value.Text = Get-AudioHotkeyText
    $value.Font = New-Object System.Drawing.Font('Segoe UI', 15, [System.Drawing.FontStyle]::Bold)
    $value.SetBounds(14, 42, 410, 36)
    $form.Controls.Add($value)

    $note = New-Object System.Windows.Forms.Label
    $note.Text = 'Fn is handled by the keyboard: if Fn+key sends nothing to Windows, use Ctrl+Alt.'
    $note.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 138)
    $note.SetBounds(14, 82, 410, 20)
    $form.Controls.Add($note)

    $captured = @{ Modifiers = @($script:Cfg.audioHotkeyModifiers); Key = [string]$script:Cfg.audioHotkeyKey }

    $form.add_KeyDown({
            param($s, $e)
            $name = $e.KeyCode.ToString()
            if ($name -match '^(ControlKey|Control|Menu|ShiftKey|LWin|RWin|LControlKey|RControlKey|LMenu|RMenu|LShiftKey|RShiftKey)$') { return }
            $modifiers = @()
            if ($e.Control) { $modifiers += 'CTRL' }
            if ($e.Alt) { $modifiers += 'ALT' }
            if ($e.Shift) { $modifiers += 'SHIFT' }
            $keyName = $name.ToUpper()
            if ($keyName -notmatch '^([A-Z0-9]|F([1-9]|1[0-2]))$') {
                $value.Text = 'use A-Z, 0-9 or F1-F12'
                $e.SuppressKeyPress = $true
                return
            }
            $captured.Modifiers = $modifiers
            $captured.Key = $keyName
            $value.Text = ((@($modifiers) -join '+') + '+' + $keyName)
            $e.SuppressKeyPress = $true
        })

    $btnOk = New-Object System.Windows.Forms.Button
    $btnOk.Text = 'OK'
    $btnOk.SetBounds(230, 120, 95, 28)
    $form.Controls.Add($btnOk)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = 'Cancel'
    $btnCancel.SetBounds(335, 120, 95, 28)
    $form.Controls.Add($btnCancel)

    $btnOk.add_Click({
            $script:Cfg.audioHotkeyModifiers = @($captured.Modifiers)
            $script:Cfg.audioHotkeyKey = [string]$captured.Key
            Save-Config
            Register-AudioHotkey
            $form.Close()
        })
    $btnCancel.add_Click({ $form.Close() })

    [void]$form.ShowDialog($script:MainForm)
    $form.Dispose()
    return ((@($captured.Modifiers) -join '+') + '+' + [string]$captured.Key)
}

function Open-SetupDialog {
    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text = 'Setup'
    $dialog.ClientSize = New-Object System.Drawing.Size(700, 508)
    $dialog.StartPosition = 'CenterParent'
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox = $false
    $dialog.MinimizeBox = $false
    $dialog.Font = New-Object System.Drawing.Font('Segoe UI', 9)

    $lblDevice = New-Object System.Windows.Forms.Label
    $lblDevice.Text = 'Capture device:'
    $lblDevice.SetBounds(12, 12, 300, 18)
    $dialog.Controls.Add($lblDevice)

    $script:CmbDevice = New-Object System.Windows.Forms.ComboBox
    $script:CmbDevice.DropDownStyle = 'DropDown'
    $script:CmbDevice.SetBounds(12, 32, 520, 24)
    $dialog.Controls.Add($script:CmbDevice)

    $btnDevices = New-Object System.Windows.Forms.Button
    $btnDevices.Text = 'Refresh'
    $btnDevices.SetBounds(544, 30, 144, 26)
    $dialog.Controls.Add($btnDevices)

    $lblFfplay = New-Object System.Windows.Forms.Label
    $lblFfplay.Text = 'ffplay.exe (the picture renderer):'
    $lblFfplay.SetBounds(12, 66, 400, 18)
    $dialog.Controls.Add($lblFfplay)

    $script:TxtFfplay = New-Object System.Windows.Forms.TextBox
    $script:TxtFfplay.SetBounds(12, 86, 520, 24)
    $dialog.Controls.Add($script:TxtFfplay)

    $btnFfplay = New-Object System.Windows.Forms.Button
    $btnFfplay.Text = 'Browse...'
    $btnFfplay.SetBounds(544, 84, 144, 26)
    $dialog.Controls.Add($btnFfplay)

    $lblLs = New-Object System.Windows.Forms.Label
    $lblLs.Text = 'LosslessScaling.exe:'
    $lblLs.SetBounds(12, 120, 300, 18)
    $dialog.Controls.Add($lblLs)

    $script:TxtLs = New-Object System.Windows.Forms.TextBox
    $script:TxtLs.SetBounds(12, 140, 520, 24)
    $dialog.Controls.Add($script:TxtLs)

    $btnLs = New-Object System.Windows.Forms.Button
    $btnLs.Text = 'Browse...'
    $btnLs.SetBounds(544, 138, 144, 26)
    $dialog.Controls.Add($btnLs)

    $btnOpenLs = New-Object System.Windows.Forms.Button
    $btnOpenLs.Text = 'Open Lossless Scaling'
    $btnOpenLs.SetBounds(12, 172, 200, 28)
    $dialog.Controls.Add($btnOpenLs)

    $script:LsStateLabel = New-Object System.Windows.Forms.Label
    $script:LsStateLabel.SetBounds(220, 172, 470, 32)
    $dialog.Controls.Add($script:LsStateLabel)

    $lblSource = New-Object System.Windows.Forms.Label
    $lblSource.Text = 'Console fps:'
    $lblSource.SetBounds(12, 216, 130, 18)
    $dialog.Controls.Add($lblSource)

    $script:NumSource = New-Object System.Windows.Forms.NumericUpDown
    $script:NumSource.Minimum = 15
    $script:NumSource.Maximum = 144
    $script:NumSource.SetBounds(150, 212, 70, 24)
    $dialog.Controls.Add($script:NumSource)

    $lblTarget = New-Object System.Windows.Forms.Label
    $lblTarget.Text = 'Target fps:'
    $lblTarget.SetBounds(270, 216, 90, 18)
    $dialog.Controls.Add($lblTarget)

    $script:NumTarget = New-Object System.Windows.Forms.NumericUpDown
    $script:NumTarget.Minimum = 30
    $script:NumTarget.Maximum = 240
    $script:NumTarget.SetBounds(360, 212, 70, 24)
    $dialog.Controls.Add($script:NumTarget)

    $script:LblMultiplier = New-Object System.Windows.Forms.Label
    $script:LblMultiplier.SetBounds(450, 216, 200, 18)
    $dialog.Controls.Add($script:LblMultiplier)

    $script:ChkPin = New-Object System.Windows.Forms.CheckBox
    $script:ChkPin.Text = 'Keep LS output on the same screen'
    $script:ChkPin.SetBounds(12, 246, 340, 22)
    $dialog.Controls.Add($script:ChkPin)

    $script:ChkMinimize = New-Object System.Windows.Forms.CheckBox
    $script:ChkMinimize.Text = 'Minimize this window while playing'
    $script:ChkMinimize.SetBounds(12, 272, 340, 22)
    $dialog.Controls.Add($script:ChkMinimize)

    $script:ChkOverlay = New-Object System.Windows.Forms.CheckBox
    $script:ChkOverlay.Text = 'Show the fps tracker in the corner while playing'
    $script:ChkOverlay.SetBounds(12, 298, 460, 22)
    $dialog.Controls.Add($script:ChkOverlay)

    $audioLabel = New-Object System.Windows.Forms.Label
    $audioLabel.Text = 'AUDIO'
    $audioLabel.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
    $audioLabel.ForeColor = [System.Drawing.Color]::FromArgb(110, 116, 128)
    $audioLabel.SetBounds(12, 332, 120, 16)
    $dialog.Controls.Add($audioLabel)

    $script:ChkAudio = New-Object System.Windows.Forms.CheckBox
    $script:ChkAudio.Text = "Play the card's audio while playing"
    $script:ChkAudio.SetBounds(12, 350, 340, 22)
    $dialog.Controls.Add($script:ChkAudio)

    $script:CmbAudio = New-Object System.Windows.Forms.ComboBox
    $script:CmbAudio.DropDownStyle = 'DropDown'
    $script:CmbAudio.SetBounds(12, 376, 520, 24)
    $dialog.Controls.Add($script:CmbAudio)

    $btnAudioRefresh = New-Object System.Windows.Forms.Button
    $btnAudioRefresh.Text = 'Refresh'
    $btnAudioRefresh.SetBounds(544, 374, 144, 26)
    $dialog.Controls.Add($btnAudioRefresh)

    $script:BtnHotkey = New-Object System.Windows.Forms.Button
    $script:BtnHotkey.Text = 'Audio bar hotkey: ' + (Get-AudioHotkeyText)
    $script:BtnHotkey.SetBounds(12, 404, 320, 28)
    $dialog.Controls.Add($script:BtnHotkey)

    $hotkeyHint = New-Object System.Windows.Forms.Label
    $hotkeyHint.Text = 'shows the volume bar over the picture'
    $hotkeyHint.ForeColor = [System.Drawing.Color]::FromArgb(120, 126, 138)
    $hotkeyHint.SetBounds(340, 408, 350, 20)
    $dialog.Controls.Add($hotkeyHint)

    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = 'In Lossless Scaling: Frame Generation = LSFG 3, multiplier = target / console, Draw FPS on.'
    $hint.SetBounds(12, 440, 680, 20)
    $dialog.Controls.Add($hint)

    $btnSave = New-Object System.Windows.Forms.Button
    $btnSave.Text = 'Save'
    $btnSave.SetBounds(470, 466, 100, 28)
    $dialog.Controls.Add($btnSave)

    $btnCancel = New-Object System.Windows.Forms.Button
    $btnCancel.Text = 'Cancel'
    $btnCancel.SetBounds(580, 466, 100, 28)
    $dialog.Controls.Add($btnCancel)

    Fill-DeviceList
    Apply-SetupFields

    $btnDevices.add_Click({ try { Fill-DeviceList } catch { } })
    $btnAudioRefresh.add_Click({ try { Fill-AudioDeviceList } catch { } })
    $script:BtnHotkey.add_Click({
            try {
                [void](Read-HotkeyCombo)
                $script:BtnHotkey.Text = 'Audio bar hotkey: ' + (Get-AudioHotkeyText)
            }
            catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
        })
    $btnFfplay.add_Click({
            $picker = New-Object System.Windows.Forms.OpenFileDialog
            $picker.Filter = 'ffplay (ffplay.exe)|ffplay.exe|Executables (*.exe)|*.exe'
            if ($picker.ShowDialog() -eq 'OK') { $script:TxtFfplay.Text = $picker.FileName }
        })
    $btnLs.add_Click({
            $picker = New-Object System.Windows.Forms.OpenFileDialog
            $picker.Filter = 'LosslessScaling (LosslessScaling.exe)|LosslessScaling.exe|Executables (*.exe)|*.exe'
            if ($picker.ShowDialog() -eq 'OK') {
                $script:TxtLs.Text = $picker.FileName
                $script:Cfg.losslessScalingPath = $picker.FileName
                Save-Config
                $script:LsStateLabel.Text = Get-LsReadyText
            }
        })
    $btnOpenLs.add_Click({
            $ls = Resolve-AppPath ([string]$script:TxtLs.Text)
            if (-not $ls -or -not (Test-Path -LiteralPath $ls)) { $ls = Find-LosslessScaling }
            if ($ls) {
                $script:Cfg.losslessScalingPath = Get-StoredPath $ls
                $script:TxtLs.Text = $script:Cfg.losslessScalingPath
                Save-Config
                if (Test-BundledLs -and (Invoke-LsRegistryFix)) { Write-Log 'applied the bundled Lossless Scaling registry fix' }
                Start-Process -FilePath $ls
                $script:LsStateLabel.Text = Get-LsReadyText
            }
            else {
                [void][System.Windows.Forms.MessageBox]::Show('LosslessScaling.exe not found. Install it, then press this again.', 'Capture Boost')
            }
        })
    $script:NumSource.add_ValueChanged({ Update-MultiplierText })
    $script:NumTarget.add_ValueChanged({ Update-MultiplierText })
    $btnSave.add_Click({ if (Collect-SetupFields) { $dialog.Close() } })
    $btnCancel.add_Click({ $dialog.Close() })

    [void]$dialog.ShowDialog($script:MainForm)
    $dialog.Dispose()
    Update-MainStatus
}

function Get-AppIcon {
    $file = Join-Path $script:Root 'Capture Boost.ico'
    if (-not (Test-Path -LiteralPath $file)) { return $null }
    try { return New-Object System.Drawing.Icon($file) } catch { return $null }
}

function Fill-PresetList {
    if (-not $script:CmbPreset) { return }
    $script:PresetBusy = $true
    try {
        $script:CmbPreset.Items.Clear()
        $index = 0
        $selected = 0
        foreach ($preset in (Get-Presets)) {
            [void]$script:CmbPreset.Items.Add([string]$preset.name)
            if ([string]$preset.id -eq [string]$script:Cfg.activePreset) { $selected = $index }
            $index++
        }
        [void]$script:CmbPreset.Items.Add('Custom')
        if ([string]$script:Cfg.activePreset -eq 'custom') { $selected = $index }
        $script:CmbPreset.SelectedIndex = $selected
    }
    finally { $script:PresetBusy = $false }
}

function Apply-SelectedPreset {
    if (-not $script:CmbPreset -or $script:CmbPreset.SelectedIndex -lt 0) { return }
    $presets = @(Get-Presets)
    $index = [int]$script:CmbPreset.SelectedIndex
    if ($index -ge $presets.Count) {
        [void](Set-ActivePreset 'custom')
        Write-Log 'preset Custom: your own numbers from Setup, VSync 1'
        Update-MainStatus
        return
    }
    $chosen = $presets[$index]
    [void](Set-ActivePreset ([string]$chosen.id))
    Update-PresetMenuChecks
    Write-Log ('preset ' + $chosen.name + ': ' + (Get-PresetSummary $chosen))
    try {
        Write-Log ('Lossless Scaling: ' + (Set-LsBoostSettings))
        Set-Status ('Preset ' + $chosen.name + ' is now in Lossless Scaling.')
    }
    catch {
        Set-Status ('Preset ' + $chosen.name + ' saved - it is applied at the next PLAY.')
        Write-Log ('Lossless Scaling: ' + $_.Exception.Message)
    }
    Update-MainStatus
}

function Start-FromMenu {
    try {
        $script:BtnPlay.Enabled = $false
        Invoke-Boost
    }
    catch {
        Set-Status 'Not playing.'
        Write-Log ('ERROR: ' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Capture Boost')
    }
    finally { $script:BtnPlay.Enabled = $true }
}

function Configure-FromMenu {
    try {
        Set-Status 'Configuring Lossless Scaling...'
        Write-Log ('Lossless Scaling: ' + (Set-LsBoostSettings))
        Set-Status 'Lossless Scaling is set up for generated frames.'
        Update-MainStatus
    }
    catch {
        Set-Status 'Lossless Scaling not configured.'
        Write-Log ('ERROR: ' + $_.Exception.Message)
        [void][System.Windows.Forms.MessageBox]::Show($_.Exception.Message, 'Capture Boost')
    }
}

function Show-DiagnosticsLines {
    try {
        foreach ($line in (Get-Diagnostics).Split("`r`n")) { if ($line) { Write-Log $line } }
    }
    catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
}

function Select-Preset([string]$id) {
    [void](Set-ActivePreset $id)
    Fill-PresetList
    Apply-SelectedPreset
    Update-PresetMenuChecks
}

function Update-PresetMenuChecks {
    if (-not $script:PresetMenuItems) { return }
    $active = [string]$script:Cfg.activePreset
    foreach ($id in $script:PresetMenuItems.Keys) {
        $script:PresetMenuItems[$id].Checked = ([string]$id -eq $active)
    }
}

function New-BoostMenuItem([string]$text, [scriptblock]$onClick) {
    $entry = New-Object System.Windows.Forms.ToolStripMenuItem $text
    $entry.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    if ($onClick) { $entry.add_Click($onClick) }
    return $entry
}

# Every menu item does something real; the menu is built from the same functions the
# buttons call, so the two can never drift apart.
function Add-MainMenu($form) {
    $form.ClientSize = New-Object System.Drawing.Size(780, 504)
    foreach ($control in @($form.Controls)) { $control.Top = $control.Top + 26 }

    $menu = New-Object System.Windows.Forms.MenuStrip
    $menu.Dock = 'Top'
    $menu.BackColor = [System.Drawing.Color]::FromArgb(20, 21, 25)
    $menu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    $menu.Padding = New-Object System.Windows.Forms.Padding(8, 3, 0, 3)
    try { $menu.Renderer = New-Object System.Windows.Forms.ToolStripProfessionalRenderer (New-Object CapBoostMenuColors) }
    catch { }
    $form.MainMenuStrip = $menu
    $form.Controls.Add($menu)

    $gameMenu = New-Object System.Windows.Forms.ToolStripMenuItem '&Game'
    $gameMenu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    [void]$gameMenu.DropDownItems.Add((New-BoostMenuItem '&Start playing' { Start-FromMenu }))
    [void]$gameMenu.DropDownItems.Add((New-BoostMenuItem 'S&top' { try { Invoke-Stop } catch { Write-Log ('ERROR: ' + $_.Exception.Message) } }))
    [void]$gameMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$gameMenu.DropDownItems.Add((New-BoostMenuItem 'E&xit' {
                try { if ($script:Boosting) { Invoke-Stop } } catch { }
                if ($script:MainForm) { $script:MainForm.Close() }
            }))
    [void]$menu.Items.Add($gameMenu)

    $setupMenu = New-Object System.Windows.Forms.ToolStripMenuItem '&Setup'
    $setupMenu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    [void]$setupMenu.DropDownItems.Add((New-BoostMenuItem '&Setup...' { try { Open-SetupDialog } catch { Write-Log ('ERROR: ' + $_.Exception.Message) } }))
    [void]$setupMenu.DropDownItems.Add((New-BoostMenuItem '&Configure Lossless Scaling' { Configure-FromMenu }))
    [void]$setupMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))

    $presetMenu = New-Object System.Windows.Forms.ToolStripMenuItem '&Preset'
    $presetMenu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    $script:PresetMenuItems = @{}
    foreach ($preset in (Get-Presets)) {
        $entry = New-BoostMenuItem ([string]$preset.name) { param($s, $e) Select-Preset ([string]$s.Tag) }
        $entry.Tag = [string]$preset.id
        [void]$presetMenu.DropDownItems.Add($entry)
        $script:PresetMenuItems[[string]$preset.id] = $entry
    }
    $customEntry = New-BoostMenuItem 'Custom' { param($s, $e) Select-Preset 'custom' }
    $customEntry.Tag = 'custom'
    [void]$presetMenu.DropDownItems.Add($customEntry)
    $script:PresetMenuItems['custom'] = $customEntry
    [void]$setupMenu.DropDownItems.Add($presetMenu)

    [void]$setupMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    $stopClosesLs = New-BoostMenuItem 'Also close Lossless Scaling on STOP' {
        param($s, $e)
        $script:Cfg.closeLosslessScalingOnStop = [bool]$s.Checked
        Save-Config
        Write-Log ('STOP also closes Lossless Scaling: ' + [bool]$s.Checked)
    }
    $stopClosesLs.CheckOnClick = $true
    $stopClosesLs.Checked = [bool]$script:Cfg.closeLosslessScalingOnStop
    [void]$setupMenu.DropDownItems.Add($stopClosesLs)
    [void]$menu.Items.Add($setupMenu)

    $toolsMenu = New-Object System.Windows.Forms.ToolStripMenuItem '&Tools'
    $toolsMenu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem ('&Audio bar  (' + (Get-AudioHotkeyText) + ')') { try { Toggle-AudioBar } catch { Write-Log ('ERROR: ' + $_.Exception.Message) } }))
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem '&Diagnose' { Show-DiagnosticsLines }))
    [void]$toolsMenu.DropDownItems.Add((New-Object System.Windows.Forms.ToolStripSeparator))
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem 'Open app &folder' {
                try { Start-Process -FilePath 'explorer.exe' -ArgumentList $script:Root } catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
            }))
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem 'Open &README' {
                try { Start-Process -FilePath (Join-Path $script:Root 'README.md') } catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
            }))
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem 'Open Lossless &Scaling' {
                try {
                    $ls = Resolve-AppPath ([string]$script:Cfg.losslessScalingPath)
                    if ($ls -and (Test-Path -LiteralPath $ls)) {
                        if ((Test-BundledLs) -and (Invoke-LsRegistryFix)) { Write-Log 'applied the bundled Lossless Scaling registry fix' }
                        Start-Process -FilePath $ls
                        Write-Log 'opened Lossless Scaling'
                    }
                    else { Write-Log 'LosslessScaling.exe not found - run Setup' }
                }
                catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
            }))
    [void]$toolsMenu.DropDownItems.Add((New-BoostMenuItem '&Restart client' {
                try {
                    Start-Process -FilePath 'powershell' -ArgumentList @('-NoProfile', '-STA', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $script:Root 'CaptureBoost.ps1'))
                    if ($script:MainForm) { $script:MainForm.Close() }
                }
                catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
            }))
    [void]$menu.Items.Add($toolsMenu)

    $helpMenu = New-Object System.Windows.Forms.ToolStripMenuItem '&Help'
    $helpMenu.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    [void]$helpMenu.DropDownItems.Add((New-BoostMenuItem '&About' {
                $text = 'Capture Boost v' + $script:Version + "`r`n`r`n" +
                    'Capture card, fullscreen picture, Lossless Scaling frame generation.' + "`r`n" +
                    'Preset: ' + (Get-PresetName) + "`r`n" +
                    'Folder: ' + $script:Root + "`r`n" +
                    'Config: ' + $script:CfgPath
                [void][System.Windows.Forms.MessageBox]::Show($text, 'About Capture Boost')
            }))
    [void]$menu.Items.Add($helpMenu)

    Update-PresetMenuChecks
}

function Build-MainForm {
    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'Capture Boost'
    $form.ClientSize = New-Object System.Drawing.Size(780, 478)
    $form.StartPosition = 'CenterScreen'
    $form.FormBorderStyle = 'FixedSingle'
    $form.MaximizeBox = $false
    $form.Font = New-Object System.Drawing.Font('Segoe UI', 10)
    $form.BackColor = [System.Drawing.Color]::FromArgb(20, 21, 25)
    $form.ForeColor = [System.Drawing.Color]::FromArgb(228, 230, 235)
    if ($script:AppIcon) { $form.Icon = $script:AppIcon }

    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'CAPTURE BOOST'
    $title.Font = New-Object System.Drawing.Font('Segoe UI', 21, [System.Drawing.FontStyle]::Bold)
    $title.ForeColor = [System.Drawing.Color]::FromArgb(246, 248, 250)
    $title.SetBounds(20, 12, 460, 44)
    $form.Controls.Add($title)

    $version = New-Object System.Windows.Forms.Label
    $version.Text = 'v' + $script:Version
    $version.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $version.ForeColor = [System.Drawing.Color]::FromArgb(112, 118, 130)
    $version.SetBounds(620, 22, 140, 22)
    $form.Controls.Add($version)

    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = 'Press PLAY. The console fills the screen; STOP closes it.'
    $subtitle.ForeColor = [System.Drawing.Color]::FromArgb(150, 156, 168)
    $subtitle.SetBounds(22, 56, 730, 20)
    $form.Controls.Add($subtitle)

    $sourceLabel = New-Object System.Windows.Forms.Label
    $sourceLabel.Text = 'SOURCE'
    $sourceLabel.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
    $sourceLabel.ForeColor = [System.Drawing.Color]::FromArgb(110, 116, 128)
    $sourceLabel.SetBounds(22, 88, 120, 16)
    $form.Controls.Add($sourceLabel)

    $script:LblCard = New-Object System.Windows.Forms.Label
    $script:LblCard.SetBounds(22, 104, 736, 20)
    $form.Controls.Add($script:LblCard)

    $boostLabel = New-Object System.Windows.Forms.Label
    $boostLabel.Text = 'BOOST'
    $boostLabel.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
    $boostLabel.ForeColor = [System.Drawing.Color]::FromArgb(110, 116, 128)
    $boostLabel.SetBounds(22, 130, 120, 16)
    $form.Controls.Add($boostLabel)

    $script:LblLs = New-Object System.Windows.Forms.Label
    $script:LblLs.SetBounds(22, 146, 736, 20)
    $form.Controls.Add($script:LblLs)

    $presetCaption = New-Object System.Windows.Forms.Label
    $presetCaption.Text = 'LS PRESET'
    $presetCaption.Font = New-Object System.Drawing.Font('Segoe UI', 7.5, [System.Drawing.FontStyle]::Bold)
    $presetCaption.ForeColor = [System.Drawing.Color]::FromArgb(110, 116, 128)
    $presetCaption.TextAlign = [System.Drawing.ContentAlignment]::MiddleRight
    $presetCaption.SetBounds(360, 126, 100, 18)
    $form.Controls.Add($presetCaption)

    $script:CmbPreset = New-Object System.Windows.Forms.ComboBox
    $script:CmbPreset.DropDownStyle = 'DropDownList'
    $script:CmbPreset.SetBounds(470, 123, 266, 24)
    $script:CmbPreset.BackColor = [System.Drawing.Color]::FromArgb(36, 38, 45)
    $script:CmbPreset.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
    $script:CmbPreset.FlatStyle = 'Flat'
    $form.Controls.Add($script:CmbPreset)

    $btnPlay = New-Object System.Windows.Forms.Button
    $btnPlay.Text = 'PLAY'
    $btnPlay.Font = New-Object System.Drawing.Font('Segoe UI', 26, [System.Drawing.FontStyle]::Bold)
    $btnPlay.SetBounds(20, 178, 740, 110)
    $btnPlay.BackColor = [System.Drawing.Color]::FromArgb(46, 160, 67)
    $btnPlay.ForeColor = [System.Drawing.Color]::White
    $btnPlay.FlatStyle = 'Flat'
    $btnPlay.FlatAppearance.BorderSize = 0
    $btnPlay.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(56, 178, 80)
    $btnPlay.Cursor = 'Hand'
    $form.Controls.Add($btnPlay)
    $script:BtnPlay = $btnPlay

    $btnStop = New-Object System.Windows.Forms.Button
    $btnStop.Text = 'STOP'
    $btnStop.SetBounds(20, 298, 190, 42)
    $btnStop.BackColor = [System.Drawing.Color]::FromArgb(120, 48, 48)
    $btnStop.ForeColor = [System.Drawing.Color]::White
    $btnStop.FlatStyle = 'Flat'
    $btnStop.FlatAppearance.BorderSize = 0
    $btnStop.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(142, 58, 58)
    $btnStop.Cursor = 'Hand'
    $form.Controls.Add($btnStop)

    $btnSetup = New-Object System.Windows.Forms.Button
    $btnSetup.Text = 'Setup'
    $btnSetup.SetBounds(220, 298, 120, 42)

    $btnConfigure = New-Object System.Windows.Forms.Button
    $btnConfigure.Text = 'Configure Lossless Scaling'
    $btnConfigure.SetBounds(350, 298, 250, 42)

    $btnDiag = New-Object System.Windows.Forms.Button
    $btnDiag.Text = 'Diagnose'
    $btnDiag.SetBounds(610, 298, 150, 42)

    foreach ($button in @($btnSetup, $btnConfigure, $btnDiag)) {
        $button.BackColor = [System.Drawing.Color]::FromArgb(36, 38, 45)
        $button.ForeColor = [System.Drawing.Color]::FromArgb(226, 228, 233)
        $button.FlatStyle = 'Flat'
        $button.FlatAppearance.BorderColor = [System.Drawing.Color]::FromArgb(58, 62, 72)
        $button.FlatAppearance.MouseOverBackColor = [System.Drawing.Color]::FromArgb(48, 51, 60)
        $button.Cursor = 'Hand'
        $form.Controls.Add($button)
    }

    $script:StatusLabel = New-Object System.Windows.Forms.Label
    $script:StatusLabel.Text = 'Ready.'
    $script:StatusLabel.ForeColor = [System.Drawing.Color]::FromArgb(160, 166, 178)
    $script:StatusLabel.SetBounds(20, 348, 740, 20)
    $form.Controls.Add($script:StatusLabel)

    $script:LogBox = New-Object System.Windows.Forms.TextBox
    $script:LogBox.Multiline = $true
    $script:LogBox.ReadOnly = $true
    $script:LogBox.ScrollBars = 'Vertical'
    $script:LogBox.BackColor = [System.Drawing.Color]::FromArgb(14, 15, 18)
    $script:LogBox.ForeColor = [System.Drawing.Color]::FromArgb(196, 200, 208)
    $script:LogBox.BorderStyle = 'None'
    $script:LogBox.Font = New-Object System.Drawing.Font('Consolas', 8.5)
    $script:LogBox.SetBounds(20, 372, 740, 92)
    $form.Controls.Add($script:LogBox)

    $btnPlay.add_Click({ Start-FromMenu })
    $btnStop.add_Click({ try { Invoke-Stop } catch { Write-Log ('ERROR: ' + $_.Exception.Message) } })
    $btnSetup.add_Click({ try { Open-SetupDialog } catch { Write-Log ('ERROR: ' + $_.Exception.Message) } })
    $btnConfigure.add_Click({ Configure-FromMenu })
    $btnDiag.add_Click({ Show-DiagnosticsLines })

    $script:CmbPreset.add_SelectedIndexChanged({
            if ($script:PresetBusy) { return }
            try { Apply-SelectedPreset } catch { Write-Log ('ERROR: ' + $_.Exception.Message) }
        })

    $form.add_Shown({
            Update-MainStatus
            Fill-PresetList
            Register-AudioHotkey
            if (-not $script:AppIcon) { Write-Log 'no icon file next to the client - using the default window icon' }
            if (-not $script:Cfg.ffplayPath) { Write-Log 'ffplay not found - will fall back to the capture app (Setup to point at ffplay.exe)' }
            $lsState = Get-LsSettings
            if ((Test-BundledLs) -and (Test-LsFrameGenerationOff $lsState)) {
                Write-Log 'Lossless Scaling is bundled but frame generation is Off - press Configure once'
            }
            Write-Log 'ready'
        })
    $form.add_FormClosed({
            Hide-FpsOverlay
            Hide-AudioBar
            if ($script:HotkeyWindow) { try { $script:HotkeyWindow.Unregister(1); $script:HotkeyWindow.DestroyHandle() } catch { } }
            if ($script:Boosting) {
                try { Invoke-Stop } catch { }
            }
        })

    Add-MainMenu $form

    return $form
}

# ---------------------------------------------------------------- entry point

$script:Cfg = Read-Config

$resolvedLs = Resolve-AppPath ([string]$script:Cfg.losslessScalingPath)
if (-not $resolvedLs -or -not (Test-Path -LiteralPath $resolvedLs)) {
    $detected = Find-LosslessScaling
    if ($detected) { $script:Cfg.losslessScalingPath = Get-StoredPath $detected; Save-Config }
}
elseif ($resolvedLs -ne [string]$script:Cfg.losslessScalingPath) {
    $script:Cfg.losslessScalingPath = Get-StoredPath $resolvedLs
}

if (-not ([string]$script:Cfg.ffplayPath) -or -not (Test-Path -LiteralPath (Resolve-AppPath ([string]$script:Cfg.ffplayPath)))) {
    $detectedFfplay = Find-Ffplay
    if ($detectedFfplay) { $script:Cfg.ffplayPath = Get-StoredPath $detectedFfplay; Save-Config }
}

if (-not ([string]$script:Cfg.ffmpegPath) -or -not (Test-Path -LiteralPath (Resolve-AppPath ([string]$script:Cfg.ffmpegPath)))) {
    $detectedFfmpeg = Find-Ffmpeg
    if ($detectedFfmpeg) { $script:Cfg.ffmpegPath = Get-StoredPath $detectedFfmpeg; Save-Config }
}

if (-not ([string]$script:Cfg.captureDevice)) {
    $detectedDevice = Find-CaptureDevice
    if ($detectedDevice) { $script:Cfg.captureDevice = $detectedDevice; Save-Config }
}

$script:AppIcon = Get-AppIcon

switch ($Mode) {
    'play' {
        try { Invoke-Boost }
        catch {
            Write-Output ('ERROR: ' + $_.Exception.Message)
            exit 1
        }
    }
    'stop' { Invoke-Stop }
    'setup' { Write-Output (Invoke-Setup) }
    'configure' {
        try { Write-Output ('Lossless Scaling: ' + (Set-LsBoostSettings)) }
        catch { Write-Output ('ERROR: ' + $_.Exception.Message); exit 1 }
    }
    'diagnose' { Write-Output (Get-Diagnostics) }
    'selftest' {
        $form = Build-MainForm
        $script:MainForm = $form
        Update-MainStatus
        Write-Output ('selftest ok: ' + $form.Controls.Count + ' controls | ' + $script:LblCard.Text + ' | ' + $script:LblLs.Text)
        $form.Dispose()
        $script:MainForm = $null
    }
    default {
        [System.Windows.Forms.Application]::EnableVisualStyles()
        $form = Build-MainForm
        $script:MainForm = $form
        [void]$form.ShowDialog()
        $form.Dispose()
    }
}
