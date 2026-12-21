using System;
using System.Diagnostics;
using System.IO;
using System.Reflection;
using System.Windows.Forms;
using System.Security.Principal;

[assembly: AssemblyTitle("LAYR Setup")]
[assembly: AssemblyProduct("LAYR")]
[assembly: AssemblyDescription("LAYR Windows installer")]
[assembly: AssemblyVersion("4.1.0.0")]
[assembly: AssemblyFileVersion("4.1.0.0")]

internal static class Setup
{
    static readonly string[] Files = {
        "Install.ps1","KeySwitch.ps1","DeviceProbe.cs","InterceptionFilter.cs","TaskbarIdentity.cs","KeySwitch.ico","LAYR-logo.png",
        "KeySwitch.exe","launcher.sha256","DriverSetup.ps1","DriverSetup.cmd","DriverRemove.cmd",
        "Emergency-Recover.cmd","Guide.txt"
    };
    [STAThread]
    static int Main(string[] args) {
        string stage=null;
        try {
            if(args.Length!=0)throw new ArgumentException("Unsupported setup arguments.");
            if(!Environment.Is64BitOperatingSystem || !Environment.Is64BitProcess)
                throw new InvalidOperationException("LAYR requires a Windows x64 computer.");
            if(!new WindowsPrincipal(WindowsIdentity.GetCurrent()).IsInRole(WindowsBuiltInRole.Administrator))
                throw new InvalidOperationException("Setup requires administrator permission.");
            // Never execute elevated scripts from a world-writable temporary folder.
            string root=Environment.GetFolderPath(Environment.SpecialFolder.ProgramFiles);
            if(String.IsNullOrEmpty(root))throw new IOException("Program Files is unavailable.");
            string candidate=Path.Combine(root,"KeySwitch.Setup-"+Guid.NewGuid().ToString("N"));
            if(Directory.Exists(candidate)||File.Exists(candidate))throw new IOException("Setup folder already exists.");
            Directory.CreateDirectory(candidate);stage=candidate;
            if((File.GetAttributes(stage)&FileAttributes.ReparsePoint)!=0)throw new IOException("Unsafe setup folder.");
            var assembly=Assembly.GetExecutingAssembly();
            foreach(string name in Files) {
                using(Stream input=assembly.GetManifestResourceStream("Payload."+name)) {
                    if(input==null||input.Length<=0||input.Length>16*1024*1024)throw new IOException("Invalid setup resource: "+name);
                    using(var output=new FileStream(Path.Combine(stage,name),FileMode.CreateNew,FileAccess.Write,FileShare.None))
                        input.CopyTo(output);
                }
            }
            string windows=Environment.GetFolderPath(Environment.SpecialFolder.Windows);
            string ps=Path.Combine(windows,"System32","WindowsPowerShell","v1.0","powershell.exe");
            var info=new ProcessStartInfo(ps,"-NoProfile -STA -ExecutionPolicy Bypass -File \""+Path.Combine(stage,"Install.ps1")+"\" -Bundled");
            info.UseShellExecute=false;info.CreateNoWindow=true;info.WorkingDirectory=windows;
            using(Process process=Process.Start(info)) {
                if(process==null)throw new IOException("Could not start setup.");
                process.WaitForExit();
                return process.ExitCode;
            }
        } catch(Exception e) {
            MessageBox.Show("安裝未完成："+e.Message,"LAYR Setup",MessageBoxButtons.OK,MessageBoxIcon.Error);
            return 1;
        } finally {
            // Delete only the unique staging directory created by this process.
            if(stage!=null)try {
                if((File.GetAttributes(stage)&FileAttributes.ReparsePoint)==0) {
                    foreach(string name in Files) {
                        string f=Path.Combine(stage,name);
                        if(File.Exists(f))File.Delete(f);
                    }
                    Directory.Delete(stage,false);
                }
            } catch {}
        }
    }
}
