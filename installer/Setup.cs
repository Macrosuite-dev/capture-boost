using System;
using System.Diagnostics;
using System.Drawing;
using System.IO;
using System.IO.Compression;
using System.Reflection;
using System.Text;
using System.Windows.Forms;
using Microsoft.Win32;

// Capture Boost setup.
//
// The portable zip is appended to this executable, so one file installs the whole app:
//   [this exe][zip][Int64 zip length][CAPBOOSTPAYLOAD1]
//
// It installs for the current user (no admin, no UAC), which is all the app needs:
//   %LOCALAPPDATA%\Programs\Capture Boost
// and writes the desktop / Start Menu shortcuts plus an entry in Apps & features.
// Without the payload (the copy installed as "Uninstall Capture Boost.exe") it starts
// the app instead. Flags: --silent, --dir <path>, --no-shortcuts, --uninstall.
static class Program
{
    const string AppName = "Capture Boost";
    internal const string Version = "@VERSION@";
    const int TrailerSize = 24;
    const string MagicText = "CAPBOOSTPAYLOAD1";

    [STAThread]
    static void Main(string[] args)
    {
        bool silent = Has(args, "--silent");
        bool uninstall = Has(args, "--uninstall");
        string dir = Value(args, "--dir");
        if (string.IsNullOrEmpty(dir)) { dir = DefaultDir(); }
        bool shortcuts = !Has(args, "--no-shortcuts");

        try
        {
            if (uninstall) { Uninstall(dir, silent); return; }
            if (PayloadLength() <= 0) { RunApp(dir); return; }
            if (silent) { Install(dir, shortcuts, true); return; }

            Application.EnableVisualStyles();
            Application.SetCompatibleTextRenderingDefault(false);
            Application.Run(new SetupForm(dir, shortcuts));
        }
        catch (Exception ex)
        {
            WriteLog("error: " + ex.Message);
            if (!silent)
            {
                MessageBox.Show(ex.Message, AppName + " setup", MessageBoxButtons.OK, MessageBoxIcon.Error);
            }
            Environment.Exit(1);
        }
    }

    static string DefaultDir()
    {
        return Path.Combine(
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            @"Programs\Capture Boost");
    }

    static string SelfPath()
    {
        return Assembly.GetExecutingAssembly().Location;
    }

    static long PayloadLength()
    {
        string self = SelfPath();
        using (FileStream fs = new FileStream(self, FileMode.Open, FileAccess.Read, FileShare.Read))
        {
            if (fs.Length < TrailerSize) { return 0; }
            fs.Seek(fs.Length - TrailerSize, SeekOrigin.Begin);
            byte[] trailer = new byte[TrailerSize];
            if (fs.Read(trailer, 0, TrailerSize) != TrailerSize) { return 0; }
            byte[] magic = Encoding.ASCII.GetBytes(MagicText);
            for (int i = 0; i < magic.Length; i++)
            {
                if (trailer[8 + i] != magic[i]) { return 0; }
            }
            return BitConverter.ToInt64(trailer, 0);
        }
    }

    static void Install(string dir, bool shortcuts, bool silent)
    {
        long length = PayloadLength();
        if (length <= 0) { throw new Exception("This installer file is incomplete - download CaptureBoost-Setup.exe again."); }

        string self = SelfPath();
        if (Directory.Exists(dir))
        {
            try { Directory.Delete(dir, true); }
            catch
            {
                throw new Exception("Close " + AppName + " first, then run the installer again.\r\n\r\n" + dir);
            }
        }
        Directory.CreateDirectory(dir);

        string zip = Path.Combine(Path.GetTempPath(), "captureboost-" + Guid.NewGuid().ToString("N") + ".zip");
        try
        {
            using (FileStream src = new FileStream(self, FileMode.Open, FileAccess.Read, FileShare.Read))
            using (FileStream dst = new FileStream(zip, FileMode.Create, FileAccess.Write))
            {
                src.Seek(src.Length - TrailerSize - length, SeekOrigin.Begin);
                CopyBytes(src, dst, length);
            }
            ZipFile.ExtractToDirectory(zip, dir);
        }
        finally
        {
            try { File.Delete(zip); } catch { }
        }

        string uninstaller = Path.Combine(dir, "Uninstall " + AppName + ".exe");
        WriteStub(self, uninstaller, length);
        if (shortcuts) { CreateShortcuts(dir, uninstaller); }
        WriteUninstallEntry(dir, uninstaller);
        WriteLog("installed " + Version + " to " + dir);
    }

    static void CopyBytes(Stream src, Stream dst, long count)
    {
        byte[] buffer = new byte[81920];
        long left = count;
        while (left > 0)
        {
            int want = (int)Math.Min(buffer.Length, left);
            int got = src.Read(buffer, 0, want);
            if (got <= 0) { throw new IOException("The installer payload is truncated."); }
            dst.Write(buffer, 0, got);
            left -= got;
        }
    }

    static void WriteStub(string self, string target, long payloadLength)
    {
        long stubLength = new FileInfo(self).Length - TrailerSize - payloadLength;
        using (FileStream src = new FileStream(self, FileMode.Open, FileAccess.Read, FileShare.Read))
        using (FileStream dst = new FileStream(target, FileMode.Create, FileAccess.Write))
        {
            long left = stubLength;
            byte[] buffer = new byte[81920];
            while (left > 0)
            {
                int got = src.Read(buffer, 0, (int)Math.Min(buffer.Length, left));
                if (got <= 0) { break; }
                dst.Write(buffer, 0, got);
                left -= got;
            }
        }
    }

    static void CreateShortcuts(string dir, string uninstaller)
    {
        string powershell = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), @"WindowsPowerShell\v1.0\powershell.exe");
        string script = Path.Combine(dir, "CaptureBoost.ps1");
        string icon = Path.Combine(dir, "Capture Boost.ico");
        string arguments = "-NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"";

        string desktop = Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory);
        CreateShortcut(Path.Combine(desktop, AppName + ".lnk"), powershell, arguments, dir, icon, "Capture Boost - one click frame generation");

        string programs = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
        string startDir = Path.Combine(programs, AppName);
        Directory.CreateDirectory(startDir);
        CreateShortcut(Path.Combine(startDir, AppName + ".lnk"), powershell, arguments, dir, icon, "Capture Boost - one click frame generation");
        CreateShortcut(Path.Combine(startDir, "Uninstall " + AppName + ".lnk"), uninstaller,
            "--uninstall --dir \"" + dir + "\"", dir, icon, "Remove Capture Boost");
    }

    static void CreateShortcut(string lnkPath, string target, string arguments, string workDir, string icon, string description)
    {
        Type shellType = Type.GetTypeFromProgID("WScript.Shell");
        object shell = Activator.CreateInstance(shellType);
        object link = shellType.InvokeMember("CreateShortcut", BindingFlags.InvokeMethod, null, shell, new object[] { lnkPath });
        Type linkType = link.GetType();
        linkType.InvokeMember("TargetPath", BindingFlags.SetProperty, null, link, new object[] { target });
        linkType.InvokeMember("Arguments", BindingFlags.SetProperty, null, link, new object[] { arguments });
        linkType.InvokeMember("WorkingDirectory", BindingFlags.SetProperty, null, link, new object[] { workDir });
        linkType.InvokeMember("Description", BindingFlags.SetProperty, null, link, new object[] { description });
        linkType.InvokeMember("WindowStyle", BindingFlags.SetProperty, null, link, new object[] { 1 });
        if (File.Exists(icon))
        {
            linkType.InvokeMember("IconLocation", BindingFlags.SetProperty, null, link, new object[] { icon + ",0" });
        }
        linkType.InvokeMember("Save", BindingFlags.InvokeMethod, null, link, null);
    }

    static void WriteUninstallEntry(string dir, string uninstaller)
    {
        using (RegistryKey key = Registry.CurrentUser.CreateSubKey(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\Capture Boost"))
        {
            key.SetValue("DisplayName", AppName);
            key.SetValue("DisplayVersion", Version);
            key.SetValue("Publisher", "Capture Boost");
            key.SetValue("InstallLocation", dir);
            key.SetValue("DisplayIcon", Path.Combine(dir, "Capture Boost.ico"));
            key.SetValue("UninstallString", "\"" + uninstaller + "\" --uninstall --dir \"" + dir + "\"");
            key.SetValue("QuietUninstallString", "\"" + uninstaller + "\" --uninstall --silent --dir \"" + dir + "\"");
            key.SetValue("NoModify", 1, RegistryValueKind.DWord);
            key.SetValue("NoRepair", 1, RegistryValueKind.DWord);

            long size = 0;
            foreach (string file in Directory.GetFiles(dir, "*", SearchOption.AllDirectories))
            {
                try { size += new FileInfo(file).Length; }
                catch { }
            }
            key.SetValue("EstimatedSize", (int)(size / 1024), RegistryValueKind.DWord);
        }
    }

    static void Uninstall(string dir, bool silent)
    {
        if (!silent)
        {
            DialogResult answer = MessageBox.Show(
                "Remove " + AppName + " and its shortcuts?\r\n\r\n" + dir,
                AppName, MessageBoxButtons.YesNo, MessageBoxIcon.Question);
            if (answer != DialogResult.Yes) { return; }
        }

        Registry.CurrentUser.DeleteSubKeyTree(@"Software\Microsoft\Windows\CurrentVersion\Uninstall\Capture Boost", false);
        TryDelete(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.DesktopDirectory), AppName + ".lnk"));
        string programs = Environment.GetFolderPath(Environment.SpecialFolder.Programs);
        TryDelete(Path.Combine(programs, AppName + ".lnk"));
        string startDir = Path.Combine(programs, AppName);
        if (Directory.Exists(startDir))
        {
            TryDelete(Path.Combine(startDir, AppName + ".lnk"));
            TryDelete(Path.Combine(startDir, "Uninstall " + AppName + ".lnk"));
            try { Directory.Delete(startDir, true); } catch { }
        }

        string self = SelfPath();
        if (Directory.Exists(dir))
        {
            foreach (string file in Directory.GetFiles(dir, "*", SearchOption.AllDirectories))
            {
                if (!string.Equals(file, self, StringComparison.OrdinalIgnoreCase)) { TryDelete(file); }
            }
        }

        // This exe cannot delete itself while running: let cmd do the last step.
        try
        {
            ProcessStartInfo info = new ProcessStartInfo("cmd.exe",
                "/c ping -n 2 127.0.0.1 >nul & rmdir /s /q \"" + dir + "\"")
            {
                CreateNoWindow = true,
                WindowStyle = ProcessWindowStyle.Hidden,
                UseShellExecute = false
            };
            Process.Start(info);
        }
        catch { }

        WriteLog("removed " + dir);
        if (!silent) { MessageBox.Show(AppName + " has been removed.", AppName, MessageBoxButtons.OK, MessageBoxIcon.Information); }
    }

    static void TryDelete(string path)
    {
        try { if (File.Exists(path)) { File.Delete(path); } } catch { }
    }

    static void RunApp(string dir)
    {
        string launcher = Path.Combine(dir, "Capture Boost.cmd");
        string script = Path.Combine(dir, "CaptureBoost.ps1");
        if (File.Exists(launcher))
        {
            Process.Start(new ProcessStartInfo(launcher) { WorkingDirectory = dir, UseShellExecute = true });
        }
        else if (File.Exists(script))
        {
            Process.Start(new ProcessStartInfo("powershell.exe",
                "-NoProfile -ExecutionPolicy Bypass -File \"" + script + "\"") { WorkingDirectory = dir, UseShellExecute = true });
        }
        else
        {
            MessageBox.Show("Capture Boost is not installed in " + dir + ".", AppName);
        }
    }

    static bool Has(string[] args, string flag)
    {
        foreach (string arg in args)
        {
            if (string.Equals(arg, flag, StringComparison.OrdinalIgnoreCase)) { return true; }
        }
        return false;
    }

    static string Value(string[] args, string flag)
    {
        for (int i = 0; i < args.Length - 1; i++)
        {
            if (string.Equals(args[i], flag, StringComparison.OrdinalIgnoreCase)) { return args[i + 1]; }
        }
        return null;
    }

    static void WriteLog(string message)
    {
        try
        {
            File.AppendAllText(
                Path.Combine(Path.GetTempPath(), "captureboost-setup.log"),
                DateTime.Now.ToString("HH:mm:ss") + "  " + message + Environment.NewLine);
        }
        catch { }
    }
}

class SetupForm : Form
{
    readonly string _dir;
    readonly bool _shortcuts;
    readonly Label _status;
    readonly Button _install;
    readonly Button _cancel;
    readonly CheckBox _desktop;
    readonly CheckBox _open;

    public SetupForm(string dir, bool shortcuts)
    {
        _dir = dir;
        _shortcuts = shortcuts;

        Text = "Capture Boost setup";
        ClientSize = new Size(560, 320);
        StartPosition = FormStartPosition.CenterScreen;
        FormBorderStyle = FormBorderStyle.FixedSingle;
        MaximizeBox = false;
        MinimizeBox = false;
        BackColor = Color.FromArgb(20, 21, 25);
        ForeColor = Color.FromArgb(228, 230, 235);
        Font = new Font("Segoe UI", 9f);

        Label title = new Label();
        title.Text = "CAPTURE BOOST";
        title.ForeColor = Color.FromArgb(246, 248, 250);
        title.Font = new Font("Segoe UI", 20f, FontStyle.Bold);
        title.SetBounds(20, 16, 520, 42);
        Controls.Add(title);

        Label subtitle = new Label();
        subtitle.Text = "Version " + Program.Version + " - capture card, fullscreen picture, Lossless Scaling frames.";
        subtitle.ForeColor = Color.FromArgb(150, 156, 168);
        subtitle.SetBounds(22, 60, 520, 20);
        Controls.Add(subtitle);

        Label target = new Label();
        target.Text = "Installs for this Windows user (no administrator needed) into:";
        target.ForeColor = Color.FromArgb(160, 166, 178);
        target.SetBounds(22, 96, 520, 20);
        Controls.Add(target);

        Label path = new Label();
        path.Text = dir;
        path.ForeColor = Color.FromArgb(226, 228, 233);
        path.BackColor = Color.FromArgb(14, 15, 18);
        path.BorderStyle = BorderStyle.FixedSingle;
        path.Padding = new Padding(6);
        path.SetBounds(22, 118, 516, 44);
        Controls.Add(path);

        _desktop = new CheckBox();
        _desktop.Text = "Create desktop and Start Menu shortcuts";
        _desktop.Checked = shortcuts;
        _desktop.ForeColor = Color.FromArgb(226, 228, 233);
        _desktop.SetBounds(22, 176, 400, 22);
        Controls.Add(_desktop);

        _open = new CheckBox();
        _open.Text = "Open Capture Boost when setup finishes";
        _open.Checked = true;
        _open.ForeColor = Color.FromArgb(226, 228, 233);
        _open.SetBounds(22, 202, 400, 22);
        Controls.Add(_open);

        _status = new Label();
        _status.Text = "Ready to install.";
        _status.ForeColor = Color.FromArgb(150, 156, 168);
        _status.SetBounds(22, 236, 516, 20);
        Controls.Add(_status);

        _install = new Button();
        _install.Text = "INSTALL";
        _install.SetBounds(22, 266, 300, 40);
        _install.FlatStyle = FlatStyle.Flat;
        _install.FlatAppearance.BorderSize = 0;
        _install.BackColor = Color.FromArgb(46, 160, 67);
        _install.ForeColor = Color.White;
        _install.Font = new Font("Segoe UI", 11f, FontStyle.Bold);
        _install.Cursor = Cursors.Hand;
        _install.Click += OnInstall;
        Controls.Add(_install);

        _cancel = new Button();
        _cancel.Text = "Cancel";
        _cancel.SetBounds(330, 266, 208, 40);
        _cancel.FlatStyle = FlatStyle.Flat;
        _cancel.FlatAppearance.BorderColor = Color.FromArgb(58, 62, 72);
        _cancel.BackColor = Color.FromArgb(36, 38, 45);
        _cancel.ForeColor = Color.FromArgb(226, 228, 233);
        _cancel.Cursor = Cursors.Hand;
        _cancel.Click += delegate { Close(); };
        Controls.Add(_cancel);

        AcceptButton = _install;
        CancelButton = _cancel;
    }

    void OnInstall(object sender, EventArgs e)
    {
        _install.Enabled = false;
        _cancel.Enabled = false;
        _status.Text = "Installing...";
        _status.ForeColor = Color.FromArgb(62, 199, 106);
        Application.DoEvents();

        try
        {
            typeof(Program).GetMethod("Install", BindingFlags.NonPublic | BindingFlags.Static)
                .Invoke(null, new object[] { _dir, _desktop.Checked, false });
        }
        catch (TargetInvocationException ex)
        {
            _install.Enabled = true;
            _cancel.Enabled = true;
            _status.Text = "Install failed.";
            _status.ForeColor = Color.FromArgb(226, 120, 120);
            MessageBox.Show(ex.InnerException == null ? ex.Message : ex.InnerException.Message,
                "Capture Boost setup", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }
        catch (Exception ex)
        {
            _install.Enabled = true;
            _cancel.Enabled = true;
            _status.Text = "Install failed.";
            _status.ForeColor = Color.FromArgb(226, 120, 120);
            MessageBox.Show(ex.Message, "Capture Boost setup", MessageBoxButtons.OK, MessageBoxIcon.Error);
            return;
        }

        _status.Text = "Installed.";
        Application.DoEvents();
        Close();
        if (_open.Checked)
        {
            try
            {
                typeof(Program).GetMethod("RunApp", BindingFlags.NonPublic | BindingFlags.Static)
                    .Invoke(null, new object[] { _dir });
            }
            catch { }
        }
    }
}
