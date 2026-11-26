# Launches ffplay on the capture card, captures its window to a PNG, then closes it.
param(
    [string]$Device = '',
    [string]$Out = 'ffplay-window.png'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

if (-not ('WinGrab' -as [type])) {
    Add-Type -ReferencedAssemblies 'System.Drawing' -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

public static class WinGrab
{
    public delegate bool EnumProc(IntPtr hwnd, IntPtr param);
    [StructLayout(LayoutKind.Sequential)] public struct RECT { public int Left, Top, Right, Bottom; }

    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc cb, IntPtr param);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr hwnd);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowTextW(IntPtr hwnd, StringBuilder text, int count);
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr hwnd, out RECT rect);
    [DllImport("user32.dll")] static extern bool PrintWindow(IntPtr hwnd, IntPtr hdc, uint flags);

    public static List<IntPtr> Find(int pid, string titleLike)
    {
        List<IntPtr> found = new List<IntPtr>();
        EnumProc cb = delegate(IntPtr hwnd, IntPtr param)
        {
            if (!IsWindowVisible(hwnd)) return true;
            uint owner;
            GetWindowThreadProcessId(hwnd, out owner);
            if (pid > 0 && owner != (uint)pid) return true;
            StringBuilder title = new StringBuilder(512);
            GetWindowTextW(hwnd, title, 512);
            string text = title.ToString();
            if (text.Length == 0) return true;
            if (titleLike.Length > 0 && text.IndexOf(titleLike, StringComparison.OrdinalIgnoreCase) < 0) return true;
            found.Add(hwnd);
            return true;
        };
        EnumWindows(cb, IntPtr.Zero);
        return found;
    }

    public static string Title(IntPtr hwnd)
    {
        StringBuilder sb = new StringBuilder(512);
        GetWindowTextW(hwnd, sb, 512);
        return sb.ToString();
    }

    public static string Capture(IntPtr hwnd, string path)
    {
        RECT rect;
        if (!GetWindowRect(hwnd, out rect)) return "GetWindowRect failed";
        int width = Math.Max(1, rect.Right - rect.Left);
        int height = Math.Max(1, rect.Bottom - rect.Top);
        using (System.Drawing.Bitmap bmp = new System.Drawing.Bitmap(width, height))
        {
            using (System.Drawing.Graphics g = System.Drawing.Graphics.FromImage(bmp))
            {
                IntPtr hdc = g.GetHdc();
                PrintWindow(hwnd, hdc, 2);
                g.ReleaseHdc(hdc);
            }
            bmp.Save(path, System.Drawing.Imaging.ImageFormat.Png);
        }
        return string.Format("{0} ({1}x{2})", path, width, height);
    }
}
'@
}

$ffplay = (Get-Command ffplay -ErrorAction SilentlyContinue).Source
if (-not $ffplay) { Write-Output 'ffplay not found'; exit 2 }
Write-Output ('ffplay: ' + $ffplay)

if (-not $Device) {
    $Device = (Get-PnpDevice -PresentOnly -Class Camera -Status OK -ErrorAction SilentlyContinue |
        Where-Object { $_.FriendlyName -notmatch 'virtual|camera app|snap' } |
        Select-Object -First 1 -ExpandProperty FriendlyName)
}
Write-Output ('device: ' + $Device)
if (-not $Device) { Write-Output 'no capture device'; exit 2 }

$argumentLine = '-f dshow -video_size 1920x1080 -framerate 60 -i "video=' + $Device + '" ' +
    '-an -fs -noborder -fflags nobuffer -flags low_delay -probesize 32 -analyzeduration 0 ' +
    '-framedrop -window_title "Capture Boost Preview"'
Write-Output ('args: ' + $argumentLine)

$process = Start-Process -FilePath $ffplay -ArgumentList $argumentLine -PassThru
Start-Sleep -Seconds 7

if ($process.HasExited) {
    Write-Output ('ffplay exited early, code ' + $process.ExitCode)
    exit 3
}

$window = [WinGrab]::Find($process.Id, '') | Select-Object -First 1
if (-not $window) { Write-Output 'no window from ffplay'; Stop-Process -Id $process.Id -Force; exit 3 }

Write-Output ('window: ' + [WinGrab]::Title($window))
Write-Output ('capture: ' + [WinGrab]::Capture($window, (Join-Path (Get-Location) $Out)))
Stop-Process -Id $process.Id -Force
Write-Output 'closed'
