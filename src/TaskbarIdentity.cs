// Windows Shell identity for the LAYR WinForms UI hosted by Windows PowerShell.
using System;
using System.Runtime.InteropServices;
using System.Runtime.InteropServices.ComTypes;

namespace LayrShell {
    public static class TaskbarIdentity {
        public const string AppId = "LAYR.KeyboardManager";
        [StructLayout(LayoutKind.Sequential)]
        struct PropertyKey {
            public Guid Format;
            public uint Id;
            public PropertyKey(uint id) { Format=new Guid("9F4C2855-9F79-4B39-A8D0-E1D42DE1D5F3"); Id=id; }
        }
        [StructLayout(LayoutKind.Sequential)]
        struct PropVariant {
            public ushort Type, Reserved1, Reserved2, Reserved3;
            public IntPtr Pointer;
            public int Extra;
        }
        [ComImport, Guid("886D8EEB-8CF2-4446-8D02-CDBA1DBDCF99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
        interface IPropertyStore {
            [PreserveSig] int GetCount(out uint count);
            [PreserveSig] int GetAt(uint index, out PropertyKey key);
            [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
            [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
            [PreserveSig] int Commit();
        }
        [DllImport("shell32.dll", CharSet=CharSet.Unicode)]
        static extern int SetCurrentProcessExplicitAppUserModelID(string id);
        [DllImport("shell32.dll")]
        static extern int GetCurrentProcessExplicitAppUserModelID(out IntPtr id);
        [DllImport("shell32.dll")]
        static extern int SHGetPropertyStoreForWindow(IntPtr hwnd, ref Guid iid, [MarshalAs(UnmanagedType.Interface)] out IPropertyStore store);
        [DllImport("ole32.dll")] static extern int PropVariantClear(ref PropVariant value);
        static void Check(int hr) { if(hr<0)Marshal.ThrowExceptionForHR(hr); }
        static void Write(IPropertyStore store,uint id,string text) {
            PropertyKey key=new PropertyKey(id);
            // VT_LPWSTR must be allocated with the COM task allocator.
            PropVariant value=new PropVariant{Type=31,Pointer=Marshal.StringToCoTaskMemUni(text)};
            try { Check(store.SetValue(ref key,ref value)); } finally { PropVariantClear(ref value); }
        }
        static string Read(IPropertyStore store,uint id) {
            PropertyKey key=new PropertyKey(id);PropVariant value;
            Check(store.GetValue(ref key,out value));
            try { return value.Type==31?Marshal.PtrToStringUni(value.Pointer):null; } finally { PropVariantClear(ref value); }
        }
        static IPropertyStore Window(IntPtr hwnd) {
            Guid iid=typeof(IPropertyStore).GUID;IPropertyStore store;
            Check(SHGetPropertyStoreForWindow(hwnd,ref iid,out store));return store;
        }
        public static void ApplyProcess() { Check(SetCurrentProcessExplicitAppUserModelID(AppId)); }
        public static string ReadProcess() {
            IntPtr id;Check(GetCurrentProcessExplicitAppUserModelID(out id));
            try{return Marshal.PtrToStringUni(id);}finally{Marshal.FreeCoTaskMem(id);}
        }
        // A matching Start menu shortcut supplies the launch command and branded icon.
        public static void ApplyShortcut(string path) {
            object link=Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046")));
            try {
                var file=(IPersistFile)link;file.Load(path,2);
                var store=(IPropertyStore)link;Write(store,5,AppId);Check(store.Commit());file.Save(path,true);
            } finally { Marshal.FinalReleaseComObject(link); }
        }
        public static string ReadShortcut(string path) {
            object link=Activator.CreateInstance(Type.GetTypeFromCLSID(new Guid("00021401-0000-0000-C000-000000000046")));
            try { ((IPersistFile)link).Load(path,0);return Read((IPropertyStore)link,5); }
            finally { Marshal.FinalReleaseComObject(link); }
        }
        // Also set the window's identity and relaunch icon before it is shown.
        public static void ApplyWindow(IntPtr hwnd,string iconPath,string launchCommand) {
            var store=Window(hwnd);
            try {
                Write(store,2,launchCommand);Write(store,3,iconPath+",0");Write(store,4,"LAYR");
                // Set ID last, after all relaunch properties.
                Write(store,5,AppId);Check(store.Commit());
            } finally { Marshal.FinalReleaseComObject(store); }
        }
        public static void ClearWindow(IntPtr hwnd) {
            var store=Window(hwnd);
            try {
                foreach(uint id in new uint[]{5,4,3,2}) {
                    PropertyKey key=new PropertyKey(id);PropVariant empty=new PropVariant();
                    Check(store.SetValue(ref key,ref empty));
                }
            } finally { Marshal.FinalReleaseComObject(store); }
        }
        public static string ReadWindowId(IntPtr hwnd) {
            var store=Window(hwnd);try{return Read(store,5);}finally{Marshal.FinalReleaseComObject(store);}
        }
        public static string ReadWindowIcon(IntPtr hwnd) {
            var store=Window(hwnd);try{return Read(store,3);}finally{Marshal.FinalReleaseComObject(store);}
        }
    }
}
