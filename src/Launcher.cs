using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Security.Principal;
using System.Windows.Forms;

[assembly: AssemblyTitle("KeySwitch")]
[assembly: AssemblyDescription("USB keyboard switching and screenshot shortcut")]
[assembly: AssemblyProduct("KeySwitch")]
[assembly: AssemblyVersion("2.4.1.0")]
[assembly: AssemblyFileVersion("2.4.1.0")]

internal static class Launcher
{
    [STAThread]
    private static void Main(string[] args)
    {
        try
        {
            string mode = "";
            if (args.Length == 1 && args[0] == "--recover") mode = " -Recover";
            else if (args.Length == 1 && args[0] == "--uninstall") mode = " -Uninstall";
            else if (args.Length != 0) throw new ArgumentException("不支援的啟動參數。");
            if (mode == " -Uninstall" && MessageBox.Show("請先從系統匣選擇「恢復並離開」。確定移除 KeySwitch？", "KeySwitch", MessageBoxButtons.YesNo, MessageBoxIcon.Question) != DialogResult.Yes) return;
            WindowsPrincipal who = new WindowsPrincipal(WindowsIdentity.GetCurrent());
            if (!who.IsInRole(WindowsBuiltInRole.Administrator))
            {
                var elevated = new ProcessStartInfo(Application.ExecutablePath, args.Length == 1 ? args[0] : "");
                elevated.UseShellExecute = true;
                elevated.Verb = "runas";
                Process.Start(elevated);
                return;
            }
            string root = Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            string folder = Path.Combine(root, "KeySwitch");
            string script = Path.Combine(folder, "KeySwitch.ps1");
            if (!File.Exists(script)) throw new FileNotFoundException("找不到已安裝的 KeySwitch。請重新執行安裝。");
            if ((File.GetAttributes(script) & FileAttributes.ReparsePoint) != 0 ||
                (File.GetAttributes(folder) & FileAttributes.ReparsePoint) != 0)
                throw new InvalidOperationException("安裝路徑安全檢查未通過。");
            if (mode == "")
            {
                try {
                    using (var m = System.Threading.Mutex.OpenExisting(@"Global\KeySwitch.UI.v1"))
                    {
                        MessageBox.Show("KeySwitch 已在背景運作，請點選右下角系統匣的圖示。", "KeySwitch");
                        return;
                    }
                } catch (System.Threading.WaitHandleCannotBeOpenedException) { }
            }
            string windows = Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string powershell = Path.Combine(windows, "System32", "WindowsPowerShell", "v1.0", "powershell.exe");
            var start = new ProcessStartInfo(powershell, "-NoProfile -STA -ExecutionPolicy Bypass -WindowStyle Hidden -File \"" + script + "\"" + mode);
            start.UseShellExecute = false;
            start.CreateNoWindow = true;
            start.WorkingDirectory = windows;
            using (Process p = Process.Start(start)) { if (p == null) throw new InvalidOperationException("啟動失敗。"); }
        }
        catch (System.ComponentModel.Win32Exception ex)
        {
            if (ex.NativeErrorCode != 1223) MessageBox.Show("啟動失敗：" + ex.Message, "KeySwitch", MessageBoxButtons.OK, MessageBoxIcon.Error);
        }
        catch (Exception ex) { MessageBox.Show(ex.Message, "KeySwitch", MessageBoxButtons.OK, MessageBoxIcon.Error); }
    }
}
