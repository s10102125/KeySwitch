// Windows native keyboard inventory; no device changes in this component.
using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading.Tasks;
namespace KeySwitch22
{
    public sealed class KeyboardInfo
    {
        public string InstanceId { get; set; }
        public string FriendlyName { get; set; }
        public string Class { get { return "Keyboard"; } }
        public string Kind { get; set; }
        public int Problem { get; set; }
        public Guid ContainerId { get; set; }
        public string[] HardwareIds { get; set; }
        public bool Connected { get { return Problem==0 && (Kind=="USB" || (Kind=="Bluetooth" && DeviceProbe.BluetoothConnected(ContainerId))); } }
    }
    public static class DeviceProbe
    {
        static readonly Guid KeyboardClass = new Guid("4d36e96b-e325-11ce-bfc1-08002be10318");
        const uint DIGCF_PRESENT = 2, DN_HAS_PROBLEM = 0x400;
        const int ERROR_NO_MORE_ITEMS = 259;
        const uint CR_NO_SUCH_DEVNODE = 0x0D;
        // Only a fresh positive Windows AssociationEndpoint status is accepted.
        static readonly object BluetoothLock = new object();
        static HashSet<Guid> bluetooth = new HashSet<Guid>();
        static long bluetoothObserved = -1;
        static bool bluetoothComplete;
        static readonly Guid SystemContainer = new Guid("00000000-0000-0000-FFFF-FFFFFFFFFFFF");
        public static bool ValidContainer(Guid id) { return id!=Guid.Empty && id!=SystemContainer; }
        public static bool PublishBluetooth(Guid[] connected,long observed) { return PublishBluetooth(connected,observed,true); }
        public static bool PublishBluetooth(Guid[] connected,long observed,bool complete)
        {
            lock(BluetoothLock) {
                long now=Stopwatch.GetTimestamp();
                var next=new HashSet<Guid>();
                if(observed>=0 && observed<=now && now-observed<=Stopwatch.Frequency*3L && connected!=null)
                    foreach(Guid id in connected)if(ValidContainer(id))next.Add(id);
                bool changed=!bluetooth.SetEquals(next)||bluetoothComplete!=complete;
                bluetoothComplete=complete;
                bluetooth=next;
                bluetoothObserved=(observed>=0 && observed<=now)?observed:-1;
                return changed;
            }
        }
        public static bool BluetoothStatusFresh()
        {
            lock(BluetoothLock) {
                long now=Stopwatch.GetTimestamp();
                return bluetoothComplete && bluetoothObserved>=0 && now>=bluetoothObserved && now-bluetoothObserved<=Stopwatch.Frequency*3L;
            }
        }
        public static bool BluetoothConnected(Guid id)
        {
            lock(BluetoothLock) {
                long now=Stopwatch.GetTimestamp();
                return ValidContainer(id) && bluetoothObserved>=0 && now>=bluetoothObserved &&
                    now-bluetoothObserved<=Stopwatch.Frequency*3L && bluetooth.Contains(id);
            }
        }
        [StructLayout(LayoutKind.Sequential)] struct DEVPROPKEY {
            public Guid fmtid;
            public uint pid;
        }
        [DllImport("cfgmgr32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
        static extern uint CM_Get_DevNode_PropertyW(uint devInst,ref DEVPROPKEY key,out uint type,[Out] byte[] value,ref uint size,uint flags);
        static Guid Container(uint devInst)
        {
            var key=new DEVPROPKEY{fmtid=new Guid("8C7ED206-3F8A-4827-B3AB-AE9E1FAEFC6C"),pid=2};
            uint type,size=16;var b=new byte[16];
            if(CM_Get_DevNode_PropertyW(devInst,ref key,out type,b,ref size,0)!=0||type!=13||size!=16)return Guid.Empty;
            return new Guid(b);
        }
        static string[] Hardware(IntPtr set,ref SP_DEVINFO_DATA d)
        {
            uint type,needed;var b=new byte[8192];
            if(!SetupDiGetDeviceRegistryPropertyW(set,ref d,1,out type,b,(uint)b.Length,out needed)||type!=7||needed>b.Length)return new string[0];
            return Encoding.Unicode.GetString(b,0,(int)needed).Split(new[]{'\0'},StringSplitOptions.RemoveEmptyEntries);
        }
        [StructLayout(LayoutKind.Sequential)]
        struct SP_DEVINFO_DATA
        {
            public uint cbSize;
            public Guid ClassGuid;
            public uint DevInst;
            public UIntPtr Reserved;
        }
        [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
        static extern IntPtr SetupDiGetClassDevsW(ref Guid classGuid, string enumerator, IntPtr hwndParent, uint flags);
        [DllImport("setupapi.dll", SetLastError=true)]
        static extern bool SetupDiEnumDeviceInfo(IntPtr set, uint index, ref SP_DEVINFO_DATA info);
        [DllImport("setupapi.dll", CharSet=CharSet.Unicode, SetLastError=true, ExactSpelling=true)]
        static extern bool SetupDiGetDeviceRegistryPropertyW(IntPtr set, ref SP_DEVINFO_DATA info, uint property, out uint type, [Out] byte[] buffer, uint size, out uint needed);
        [DllImport("setupapi.dll", SetLastError=true)]
        static extern bool SetupDiDestroyDeviceInfoList(IntPtr set);
        [DllImport("cfgmgr32.dll", CharSet=CharSet.Unicode, ExactSpelling=true)]
        static extern uint CM_Get_Device_IDW(uint devInst, StringBuilder buffer, uint length, uint flags);
        [DllImport("cfgmgr32.dll", ExactSpelling=true)]
        static extern uint CM_Get_Parent(out uint parent, uint devInst, uint flags);
        [DllImport("cfgmgr32.dll", ExactSpelling=true)]
        static extern uint CM_Get_DevNode_Status(out uint status, out uint problem, uint devInst, uint flags);
        static string Id(uint devInst)
        {
            var sb = new StringBuilder(1024);
            return CM_Get_Device_IDW(devInst,sb,(uint)sb.Capacity,0)==0 ? sb.ToString() : null;
        }
        static int Problem(uint devInst)
        {
            uint status, problem;
            if(CM_Get_DevNode_Status(out status,out problem,devInst,0)!=0)return -1;
            return (status & DN_HAS_PROBLEM)!=0?(int)problem:0;
        }
        static string Name(IntPtr set,ref SP_DEVINFO_DATA d,uint property)
        {
            uint kind,needed;
            var b=new byte[4096];
            if(!SetupDiGetDeviceRegistryPropertyW(set,ref d,property,out kind,b,(uint)b.Length,out needed))return null;
            if(kind!=1 && kind!=2)return null;
            return Encoding.Unicode.GetString(b,0,(int)Math.Min(needed,(uint)b.Length)).TrimEnd('\0');
        }
        // Conservative classification: only a confirmed USB VID/PID ancestry or local ACPI.
        public static string Classify(string id, string[] parents, bool complete)
        {
            if(String.IsNullOrEmpty(id))return "Other";
            var chain=new List<string>();chain.Add(id);if(parents!=null)chain.AddRange(parents);
            bool usb=false,usbPath=false,localAcpi=false;
            foreach(string x in chain)
            {
                if(String.IsNullOrEmpty(x))continue;
                if(Regex.IsMatch(x,@"^(BTH|BTHENUM|BTHLE|BTHLEDEVICE)\\",RegexOptions.IgnoreCase))return "Bluetooth";
                if(Regex.IsMatch(x,@"^USB\\VID_[0-9A-F]{4}&PID_[0-9A-F]{4}",RegexOptions.IgnoreCase))usb=true;
                if(x.StartsWith("USB\\",StringComparison.OrdinalIgnoreCase))usbPath=true;
                if(Regex.IsMatch(x,@"^ACPI\\(?!PNP0A|PNP0C02)",RegexOptions.IgnoreCase))localAcpi=true;
            }
            if(usb)return "USB";
            if(usbPath)return "Other";
            if(id.StartsWith("ACPI\\",StringComparison.OrdinalIgnoreCase))return "Internal";
            if(id.StartsWith("HID\\CONVERTEDDEVICE",StringComparison.OrdinalIgnoreCase))return "Other";
            if(complete && id.StartsWith("HID\\",StringComparison.OrdinalIgnoreCase) && localAcpi)return "Internal";
            return "Other";
        }
        static string GetKind(uint devInst,string id)
        {
            var ancestors=new List<string>();
            var seen=new HashSet<uint>();seen.Add(devInst);
            uint current=devInst;
            bool complete=false;
            for(int i=0;i<24;i++)
            {
                uint parent;
                uint r=CM_Get_Parent(out parent,current,0);
                if(r!=0){complete=r==CR_NO_SUCH_DEVNODE;break;}
                if(!seen.Add(parent))break;
                string name=Id(parent);
                if(String.IsNullOrEmpty(name))break;
                ancestors.Add(name);current=parent;
                if(name.StartsWith("HTREE\\ROOT\\",StringComparison.OrdinalIgnoreCase) || name.Equals("HTREE\\ROOT\\0",StringComparison.OrdinalIgnoreCase)){complete=true;break;}
            }
            return Classify(id,ancestors.ToArray(),complete);
        }
        public static bool SelectedInstance(string id, string[] selected) {
            if(String.IsNullOrEmpty(id))return false;
            if(selected==null)return true;
            foreach(string candidate in selected)
                if(String.Equals(id,candidate,StringComparison.OrdinalIgnoreCase))return true;
            return false;
        }
        public static KeyboardInfo[] Snapshot(){return SnapshotCore(null);}
        static KeyboardInfo[] SnapshotCore(string[] selected)
        {
            Guid g=KeyboardClass;IntPtr set=SetupDiGetClassDevsW(ref g,null,IntPtr.Zero,DIGCF_PRESENT);
            if(set==new IntPtr(-1))throw new Win32Exception(Marshal.GetLastWin32Error());
            try
            {
                var result=new List<KeyboardInfo>();
                for(uint index=0;index<512;index++)
                {
                    var d=new SP_DEVINFO_DATA();d.cbSize=(uint)Marshal.SizeOf(typeof(SP_DEVINFO_DATA));
                    if(!SetupDiEnumDeviceInfo(set,index,ref d))
                    {
                        int err=Marshal.GetLastWin32Error();
                        if(err==ERROR_NO_MORE_ITEMS)return result.ToArray();
                        throw new Win32Exception(err);
                    }
                    if(d.ClassGuid!=KeyboardClass)continue;
                    string id=Id(d.DevInst);if(!SelectedInstance(id,selected))continue;
                    string name=Name(set,ref d,12);
                    if(String.IsNullOrEmpty(name))name=Name(set,ref d,0);
                    if(String.IsNullOrEmpty(name))name="Keyboard";
                    result.Add(new KeyboardInfo{InstanceId=id,FriendlyName=name,Kind=GetKind(d.DevInst,id),Problem=Problem(d.DevInst),ContainerId=Container(d.DevInst),HardwareIds=Hardware(set,ref d)});
                }
                throw new InvalidOperationException("Too many keyboard devices.");
            }
            finally{SetupDiDestroyDeviceInfoList(set);}
        }
        // Use the same present-only inventory and ancestry checks, but skip metadata
        // for unrelated keyboards. Exact IDs only; no VID/PID guessing or stale cache.
        public static Task<KeyboardInfo[]> SnapshotSelectedAsync(string[] ids) {
            if(ids==null||ids.Length==0||ids.Length>2)throw new ArgumentException("Invalid selected keyboard IDs.");
            var selected=(string[])ids.Clone();
            foreach(string id in selected)if(String.IsNullOrWhiteSpace(id))throw new ArgumentException("Missing keyboard ID.");
            return Task.Factory.StartNew<KeyboardInfo[]>(()=>SnapshotCore(selected),System.Threading.CancellationToken.None,TaskCreationOptions.None,TaskScheduler.Default);
        }
        public static Task<KeyboardInfo[]> SnapshotAsync()
        {
            return Task.Factory.StartNew<KeyboardInfo[]>(Snapshot,System.Threading.CancellationToken.None,TaskCreationOptions.None,TaskScheduler.Default);
        }
    }
}
