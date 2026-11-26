# Grabs the main window of a process (or a titled window) into a PNG so the text
# of an error dialog can be read. Debug helper.
param(
    [int]$ProcessId = 0,
    [string]$TitleLike = '',
    [string]$Out = 'window.png'
)

$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Drawing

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
        return string.Format("saved {0} ({1}x{2})", path, width, height);
    }
}
'@

$windows = @()
if ($ProcessId -gt 0) { $windows = [WinGrab]::Find($ProcessId, $TitleLike) }
else { $windows = [WinGrab]::Find(0, $TitleLike) }
if ($windows.Count -eq 0) { Write-Output 'no window matched'; exit 2 }

$target = $windows[0]
Write-Output ('window handle: 0x' + $target.ToInt64().ToString('X'))
Write-Output ([WinGrab]::Capture($target, $Out))
