// LAYR 4.0.7 beta experimental: one locally selected HP PS/2 keyboard only.
// Uses the public Interception 1.0.1 API. No key contents are logged or saved.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.IO;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;
using System.Threading;
using System.Threading.Tasks;

namespace KeySwitch23
{
    public sealed class RecoveryNotification {
        public int Serial {get;private set;}
        public string Title {get;private set;}
        public string Detail {get;private set;}
        public bool IsFailure {get;private set;}
        public RecoveryNotification(int serial,string title,string detail,bool failure=false){Serial=serial;Title=title;Detail=detail;IsFailure=failure;}
    }
    // Bounded thread-safe FIFO: a rapid enable/release must not overwrite an undisplayed event.
    public sealed class FilterNoticeQueue {
        private readonly Queue<RecoveryNotification> pending=new Queue<RecoveryNotification>();
        private readonly object sync=new object();
        private RecoveryNotification latest;
        public RecoveryNotification Latest {get{lock(sync)return latest;}}
        public void Publish(RecoveryNotification notice){
            if(notice==null)return;
            lock(sync){if(pending.Count>=32)pending.Dequeue();pending.Enqueue(notice);latest=notice;}
        }
        public RecoveryNotification[] Drain(){
            lock(sync){var result=pending.ToArray();pending.Clear();return result;}
        }
        public void Clear(){lock(sync){pending.Clear();latest=null;}}
    }
    // Only notification timing is debounced; recovery itself is immediate.
    public sealed class ConnectionNoticeTracker {
        private bool recovering,initialPublished;
        private long stableSince=-1;
        // First confirmed shield gets its own event. Later restarts require stable reconnection.
        public string ProtectionConfirmed(long now){
            if(!initialPublished){initialPublished=true;recovering=false;stableSince=-1;return "initial";}
            return Protected(now)?"reconnected":null;
        }
        public bool Disconnected(){
            stableSince=-1;
            if(recovering)return false;
            recovering=true;return true;
        }
        public void Uncertain(){stableSince=-1;}
        public bool Protected(long now){
            if(!recovering)return false;
            if(stableSince<0||now<stableSince)stableSince=now;
            if(now-stableSince<1500)return false;
            recovering=false;stableSince=-1;return true;
        }
        // Measure freshness from request start, not task completion.
        public static bool FreshObservation(long started,long now,long maxAge){
            return started>=0&&now>=started&&maxAge>=0&&now-started<=maxAge;
        }
        public static bool PowerGap(long previous,long current){
            return current<previous || current-previous>TimeSpan.FromSeconds(5).Ticks;
        }
    }
    // Physical proof is scoped to one newly created, uniquely verified filter context.
    // Only ephemeral down identifiers are held; no text, scan codes or key history are logged.
    public sealed class PhysicalProof {
        private readonly HashSet<int> down=new HashSet<int>();
        public int Packets {get;private set;}
        public bool DownSeen {get;private set;}
        public bool UpSeen {get;private set;}
        public void Reset(){down.Clear();Packets=0;DownSeen=false;UpSeen=false;}
        public bool Observe(int code,int state){
            if(code<=0||code>65535||(state&~7)!=0)return false;
            if(Packets<10000)Packets++;
            int identity=code|((state&6)<<16);
            if((state&1)==0){
                DownSeen=true;if(down.Count>=16)down.Clear();down.Add(identity);return false;
            }
            UpSeen=true;return down.Remove(identity);
        }
    }
    // A missed proof may not silently re-arm: the user requests a new bounded attempt.
    public sealed class ProofRetryGate {
        private volatile bool required;
        private int requested;
        public bool Required {get{return required;}}
        public void Reset(){required=false;Interlocked.Exchange(ref requested,0);}
        public void WaitForRetry(){Interlocked.Exchange(ref requested,0);required=true;}
        public bool RequestRetry(){
            if(!required)return false;
            Interlocked.Exchange(ref requested,1);return true;
        }
        public bool ConsumeRetry(){
            if(!required||Interlocked.Exchange(ref requested,0)==0)return false;
            required=false;return true;
        }
    }
    public sealed class HpInputFilter
    {
        private readonly string dll, internalId, externalId, externalKind, pauseFile, usbVidPid;
        private Guid bluetoothContainer;
        private string[] bluetoothHardware = new string[0];
        private volatile bool stop, running, blocked;
        private volatile bool awaitingProof;
        private readonly ProofRetryGate proofGate=new ProofRetryGate();
        private int proofGeneration, deferGeneration;
        private long proofEndsAt;
        public const int ProofWindowSeconds=30;
        public bool ProofRetryRequired {get{return proofGate.Required;}}
        public int ProofGeneration {get{return Interlocked.CompareExchange(ref proofGeneration,0,0);}}
        public int ProofSecondsRemaining {
            get {
                if(!awaitingProof)return 0;
                long ticks=Interlocked.Read(ref proofEndsAt)-Stopwatch.GetTimestamp();
                return (int)Math.Max(0,Math.Min(ProofWindowSeconds,Math.Ceiling((double)ticks/Stopwatch.Frequency)));
            }
        }
        public bool RequestProofRetry(){return running&&!StopRequested()&&!releaseFailed&&proofGate.RequestRetry();}
        public bool RequestProofDefer(){
            if(!running||!awaitingProof||StopRequested())return false;
            Interlocked.Exchange(ref deferGeneration,ProofGeneration);return true;
        }
        private bool recoveryPending, externalConnected, externalSeen;
        private ConnectionNoticeTracker notices=new ConnectionNoticeTracker();
        private volatile bool powerPause,releaseFailed;
        public bool ReleaseFailed {get{return releaseFailed;}}
        private bool powerSubscribed;
        private int noticeSerial;
        private readonly FilterNoticeQueue notifications=new FilterNoticeQueue();
        public RecoveryNotification Notification {get{return notifications.Latest;}}
        public RecoveryNotification[] DrainNotifications(){return notifications.Drain();}
        // Pure message construction, independently tested without a driver.
        public static RecoveryNotification RecoveryMessage(int serial,string reason,bool released){
            if(!released)return new RecoveryNotification(serial,"內建鍵盤恢復未確認","請使用緊急恢復或重新開機。",true);
            string title=reason=="usb-missing"?"外接鍵盤已斷開":reason=="bluetooth-unconfirmed"?"藍牙鍵盤未確認連線":reason=="pause"?"已取消鍵盤屏蔽":reason=="power"?"睡眠／喚醒安全暫停":reason=="auto-error"?"屏蔽已自動停止":reason=="check-retry"?"裝置確認暫時失敗":"裝置變更，已暫時解除屏蔽";
            return new RecoveryNotification(serial,title,reason=="check-retry"?"已解除屏蔽；等待新一輪安全確認。":"LAYR 已解除內建鍵盤輸入屏蔽。");
        }
        public static RecoveryNotification ProtectionMessage(int serial,string kind){
            return kind=="reconnected"?new RecoveryNotification(serial,"外接鍵盤已重新連線","已重新確認內建鍵盤屏蔽。"):new RecoveryNotification(serial,"內建鍵盤屏蔽已啟用","已確認屏蔽；請確認外接鍵盤正常。");
        }
        public static RecoveryNotification SessionEndMessage(int serial,string reason,string error){
            if(reason=="auto-error")return new RecoveryNotification(serial,"屏蔽未啟用或已停止",String.IsNullOrEmpty(error)?"請檢查 LAYR 狀態後重新啟用。":error,true);
            if(reason=="power")return new RecoveryNotification(serial,"睡眠／喚醒安全暫停","未維持屏蔽，請手動重新啟用。");
            return new RecoveryNotification(serial,"已取消鍵盤屏蔽","已暫停屏蔽；請確認內建鍵盤可用。");
        }
        private void PublishProtection(long now){
            string notice=notices.ProtectionConfirmed(now);
            if(notice!=null)notifications.Publish(ProtectionMessage(++noticeSerial,notice));
        }
        private bool PublishRecovery(string reason){
            if(releaseFailed||!recoveryPending)return false;
            recoveryPending=false;
            if(reason=="pause"||reason=="power"||reason=="auto-error"||notices.Disconnected()){
                notifications.Publish(RecoveryMessage(++noticeSerial,reason,true));return true;
            }
            return false;
        }
        private void PublishFailure(){
            releaseFailed=true;recoveryPending=false;
            var last=notifications.Latest;
            if(last==null||last.Title!="內建鍵盤恢復未確認")
                notifications.Publish(RecoveryMessage(++noticeSerial,"failure",false));
        }
        private int deviceRevision,topologyRevision;
        public bool IsAwaitingProof { get { return awaitingProof; } }
        // The UI increments this on WM_DEVICECHANGE; the worker owns the driver context.
        public void NotifyDeviceChange(){Interlocked.Increment(ref deviceRevision);}
        // Generic topology/arrival events request an immediate selected-device check;
        // actual removal and power events still take the immediate release path.
        public void NotifyTopologyChange(){Interlocked.Increment(ref topologyRevision);}
        private volatile string status = "準備中";
        private Thread worker;
        public bool IsRunning { get { return running; } }
        public bool IsStopping { get { return StopRequested(); } }
        public bool IsBlocked { get { return blocked; } }
        public string Status { get { return status; } }
        public HpInputFilter(string dllPath,string builtIn,string external,string kind,string pausePath)
        {
            if(!IsHpInstance(builtIn))
                throw new ArgumentException("本試驗版只允許 HP ACPI HPQ8001 內建鍵盤。");
            if(String.IsNullOrEmpty(external)||Eq(builtIn,external)||(kind!="USB"&&kind!="Bluetooth"))
                throw new ArgumentException("外接鍵盤類型或識別不合法。");
            if(kind=="USB") {
                Match m=Regex.Match(external,@"VID_[0-9A-F]{4}&PID_[0-9A-F]{4}",RegexOptions.IgnoreCase);
                if(!m.Success)throw new ArgumentException("無法確認外接 USB 鍵盤的 VID/PID。");
                usbVidPid=m.Value;
            }
            dll=dllPath;internalId=builtIn;externalId=external;externalKind=kind;pauseFile=pausePath;
        }
        public void Start()
        {
            if(running)throw new InvalidOperationException("已經執行中。");
            stop=false;powerPause=false;releaseFailed=false;proofGate.Reset();Interlocked.Exchange(ref deferGeneration,0);Interlocked.Exchange(ref proofEndsAt,0);notices=new ConnectionNoticeTracker();running=true;recoveryPending=false;externalConnected=false;externalSeen=false;notifications.Clear();noticeSerial=0;
            // The system power event reaches a C# callback even if the WinForms timer is busy.
            try{Microsoft.Win32.SystemEvents.PowerModeChanged+=OnPowerMode;powerSubscribed=true;}catch{powerSubscribed=false;}
            try{worker=new Thread(Run);worker.IsBackground=true;worker.Name="KeySwitch HP keyboard filter";worker.Start();}
            catch{UnsubscribePower();running=false;throw;}
        }
        public void RequestStop(){stop=true;}
        public void RequestPowerPause(){powerPause=true;stop=true;}
        private void OnPowerMode(object sender,Microsoft.Win32.PowerModeChangedEventArgs e){
            if(e.Mode==Microsoft.Win32.PowerModes.Suspend||e.Mode==Microsoft.Win32.PowerModes.Resume)RequestPowerPause();
        }
        private void UnsubscribePower(){
            if(powerSubscribed){try{Microsoft.Win32.SystemEvents.PowerModeChanged-=OnPowerMode;}catch{}powerSubscribed=false;}
        }
        public bool WaitStopped(int milliseconds){return worker==null||worker.Join(milliseconds);}
        private bool StopRequested(){return stop||File.Exists(pauseFile);}
        private static bool Eq(string a,string b){return String.Equals(a,b,StringComparison.OrdinalIgnoreCase);}
        private bool ValidSnapshot(KeySwitch22.KeyboardInfo[] devices)
        {
            bool a=false,b=false;externalConnected=false;externalSeen=false;
            foreach(var d in devices)
            {
                if(Eq(d.InstanceId,internalId)&&d.Kind=="Internal"&&d.Problem==0)a=true;
                if(Eq(d.InstanceId,externalId)&&d.Kind==externalKind)externalSeen=true;
                if(Eq(d.InstanceId,externalId)&&d.Kind==externalKind&&d.Connected){
                    if(externalKind=="Bluetooth") {
                        if(bluetoothContainer!=Guid.Empty && bluetoothContainer!=d.ContainerId)return false;
                        bluetoothContainer=d.ContainerId;bluetoothHardware=d.HardwareIds??new string[0];
                    }
                    b=true;
                }
            }
            externalConnected=b;return a&&b;
        }
        static bool IsHpInstance(string s)
        {
            return !String.IsNullOrEmpty(s) &&
                (s.StartsWith(@"ACPI\HPQ8001\",StringComparison.OrdinalIgnoreCase) ||
                 s.StartsWith(@"ACPI\VEN_HPQ&DEV_8001\",StringComparison.OrdinalIgnoreCase));
        }
        static bool IsHpId(string s)
        {
            return Eq(s,@"ACPI\HPQ8001") || Eq(s,@"ACPI\VEN_HPQ&DEV_8001") || IsHpInstance(s);
        }
        private bool StillTarget(Api api,IntPtr context,int device)
        {
            if(device<1||device>10)return false;
            bool hp=false;
            foreach(string id in api.HardwareIds(context,device)){
                if(ExternalHardware(id))return false;
                if(IsHpId(id))hp=true;
            }
            return hp;
        }
        // Generic keyboard compatible IDs are never accepted as Bluetooth device proof.
        public static bool BluetoothHardwareMatch(string candidate,string[] ids) {
            if(String.IsNullOrEmpty(candidate)||ids==null||
                !Regex.IsMatch(candidate,@"VID[_&][0-9A-F]+.*PID[_&][0-9A-F]+",RegexOptions.IgnoreCase))return false;
            foreach(string id in ids)if(Eq(candidate,id))return true;
            return false;
        }
        private bool ExternalHardware(string id) {
            return externalKind=="USB"?(!String.IsNullOrEmpty(usbVidPid)&&id.IndexOf(usbVidPid,StringComparison.OrdinalIgnoreCase)>=0):
                BluetoothHardwareMatch(id,bluetoothHardware);
        }
        private bool LiveBluetooth() {
            return externalKind!="Bluetooth"||KeySwitch22.DeviceProbe.BluetoothConnected(bluetoothContainer);
        }
        int FindDevice(Api api,IntPtr context)
        {
            int target=0,count=0;int ext=0;
            for(int d=1;d<=10;d++)
            {
                if(api.GetFilter(context,d)!=0)throw new InvalidOperationException("已有其他輸入過濾程式使用鍵盤，拒絕重疊屏蔽。");
                string[] ids=api.HardwareIds(context,d);
                bool hp=false, external=false;
                foreach(string id in ids)
                {
                    if(IsHpId(id)) hp=true;
                    if(ExternalHardware(id)) external=true;
                }
                if(hp){target=d;count++;}
                if(external && !hp)ext++;
            }
            if(count!=1)throw new InvalidOperationException("Interception 未能唯一識別 HPQ8001 內建鍵盤。");
            if(ext==0||(externalKind=="Bluetooth"&&ext!=1))throw new InvalidOperationException("Interception 未能安全識別所選外接鍵盤；已停止屏蔽。");
            return target;
        }
        public static bool IsClearedFilter(ushort mask){return mask==0;}
        public static string ClassifyFilterMask(ushort mask){
            return mask==0?"proof":(mask&0x000f)==0x000f?"confirmed":"partial";
        }
        public static bool RequiresDefinedMaskRetry(ushort mask){return ClassifyFilterMask(mask)!="confirmed";}
        public static string ProofTimeoutMessage(ushort allMask,ushort definedMask,PhysicalProof proof){
            return String.Format("屏蔽驗證逾時：ALL=0x{0:X4}、有效遮罩=0x{1:X4}；{2}。已要求解除屏蔽。",
                allMask,definedMask,proof.Packets==0?"未收到內建鍵盤訊號":proof.DownSeen&&!proof.UpSeen?"收到按下訊號但未收到放開":!proof.DownSeen&&proof.UpSeen?"收到放開訊號但未收到按下":"未收到相符的內建按下／放開訊號");
        }
        void Release(Api api,ref IntPtr context,ref int target)
        {
            notices.Uncertain();
            bool wasProtected=blocked||awaitingProof;
            blocked=false;awaitingProof=false;Interlocked.Exchange(ref proofEndsAt,0);
            if(context==IntPtr.Zero)return;
            try {
              try {
                if(target>0){
                    int chosen=target;
                    Api.Predicate only=delegate(int d){return d==chosen?1:0;};
                    api.SetFilter(context,only,0);
                    if(!IsClearedFilter(api.GetFilter(context,chosen)))
                        throw new InvalidOperationException("驅動未確認清除屏蔽遮罩。");
                    // Drain only already-pending packets from the targeted device.
                    // They were generated while the internal keyboard was being suppressed.
                    IntPtr stroke=Marshal.AllocHGlobal(32);
                    try{
                        for(int i=0;i<64;i++){
                            int d=api.Wait(context,0); if(d==0)break;
                            if(d<1||d>20)break;
                            if(api.Receive(context,d,stroke,1)<=0)break;
                            if((d!=chosen||!StillTarget(api,context,d))&&api.Send(context,d,stroke,1)!=1)
                                throw new InvalidOperationException("解除期間未確認轉發非目標封包。");
                        }
                    } finally{Marshal.FreeHGlobal(stroke);}
                }
            } finally {
                api.Destroy(context);context=IntPtr.Zero;target=0;
            }
              // Set only when release and context destruction both returned successfully.
              if(wasProtected)recoveryPending=true;
            }catch{PublishFailure();throw;}
        }
        private void Run()
        {
            IntPtr context=IntPtr.Zero,stroke=IntPtr.Zero;
            int target=0;
            Api api=null;
            string terminalError=null;
            try
            {
                status="正在檢查驅動及指定外接鍵盤…";
                api=new Api(dll);
                stroke=Marshal.AllocHGlobal(32);
                var watch=Stopwatch.StartNew();
                long lastSafe=-10000,nextProbe=0,started=0,proofDeadline=0,nextMaskCheck=0,lastProofPrompt=-10000;
                long previousWall=DateTime.UtcNow.Ticks;
                int revision=Interlocked.CompareExchange(ref deviceRevision,0,0);
                int topology=Interlocked.CompareExchange(ref topologyRevision,0,0);
                bool refresh=false,probeExpired=false;
                bool valid=false,obsolete=false;
                var proof=new PhysicalProof();
                ushort firstReadback=0,definedReadback=0;
                Task<KeySwitch22.KeyboardInfo[]> pending=null;
                while(!StopRequested())
                {
                    long now=watch.ElapsedMilliseconds;
                    long wall=DateTime.UtcNow.Ticks;
                    if(ConnectionNoticeTracker.PowerGap(previousWall,wall)){
                        powerPause=true;stop=true;
                        break;
                    }
                    previousWall=wall;
                    int deferredGen=Interlocked.Exchange(ref deferGeneration,0);
                    bool deferred=deferredGen>0&&deferredGen==ProofGeneration;
                    if(deferred||(awaitingProof&&proofDeadline>0&&now>=proofDeadline)){
                        string detail=deferred?"已選擇稍後驗證。":ProofTimeoutMessage(firstReadback,definedReadback,proof);
                        // Fail open: fully release first. A release failure remains terminal.
                        Release(api,ref context,ref target);
                        proof.Reset();proofDeadline=0;recoveryPending=false;notices.Disconnected();
                        proofGate.WaitForRetry();valid=false;lastSafe=-10000;nextProbe=now;obsolete=pending!=null;
                        status="等待重新驗證・內建鍵盤已解除屏蔽";
                        notifications.Publish(new RecoveryNotification(++noticeSerial,"等待重新驗證",
                            "已解除屏蔽；點「重新驗證」後按內建 A 鍵。"+detail));
                        continue;
                    }
                    if(proofGate.ConsumeRetry()){
                        // Require a fresh selected-device observation before a new context.
                        valid=false;lastSafe=-10000;obsolete=pending!=null;refresh=true;nextProbe=now;
                        status="正在重新確認裝置・等候驗證…";
                    }
                    int currentRevision=Interlocked.CompareExchange(ref deviceRevision,0,0);
                    if(currentRevision!=revision){
                        revision=currentRevision;
                        valid=false;obsolete=pending!=null;proof.Reset();proofDeadline=0;
                        Release(api,ref context,ref target);
                        lastSafe=-10000;nextProbe=now+180;
                        status="裝置已變更・正在安全確認外接鍵盤…";
                    }
                    int currentTopology=Interlocked.CompareExchange(ref topologyRevision,0,0);
                    if(currentTopology!=topology){
                        topology=currentTopology;refresh=true;
                        // Never use an in-flight pre-change result to arm a new context.
                        if(context==IntPtr.Zero){valid=false;lastSafe=-10000;obsolete=pending!=null;}
                    }
                    if(pending==null && (refresh||now>=nextProbe)){
                        started=now;obsolete=false;refresh=false;probeExpired=false;
                        pending=KeySwitch22.DeviceProbe.SnapshotSelectedAsync(new[]{internalId,externalId});
                    }
                    if(pending!=null && pending.IsCompleted){
                        if(!obsolete){
                            if(pending.Status!=TaskStatus.RanToCompletion||!ConnectionNoticeTracker.FreshObservation(started,watch.ElapsedMilliseconds,1500)){
                                if(pending.IsFaulted){var ignored=pending.Exception;}
                                valid=false;lastSafe=-10000;
                                Release(api,ref context,ref target);PublishRecovery("check-retry");
                                proof.Reset();proofDeadline=0;nextProbe=watch.ElapsedMilliseconds+700;
                                status="裝置確認暫時失敗・已解除屏蔽，等待重試";
                            }else{
                                valid=ValidSnapshot(pending.Result);
                                if(valid)lastSafe=started;
                                if(context!=IntPtr.Zero&&(!valid||!StillTarget(api,context,target))){
                                    if(valid)throw new InvalidOperationException("內建鍵盤驅動識別已變更，已停止屏蔽。");
                                    Release(api,ref context,ref target);proof.Reset();proofDeadline=0;
                                }
                                if(recoveryPending)PublishRecovery(valid||externalConnected?"device-check":externalKind=="USB"?(!externalSeen?"usb-missing":"device-check"):"bluetooth-unconfirmed");
                                nextProbe=watch.ElapsedMilliseconds+(valid?700:1000);
                            }
                        }
                        if(pending.IsFaulted){var ignored=pending.Exception;}
                        pending=null;obsolete=false;probeExpired=false;
                    }
                    if(pending!=null && !probeExpired && now-started>1500){
                        probeExpired=true;obsolete=true;valid=false;lastSafe=-10000;
                        Release(api,ref context,ref target);PublishRecovery("check-retry");
                        proof.Reset();proofDeadline=0;nextProbe=now+700;
                        status="裝置查詢逾時・已解除屏蔽，等待安全重試";
                        // Wait for the single pending scan; never spawn unbounded retries.
                    }
                    if(context!=IntPtr.Zero && !LiveBluetooth()){
                        valid=false;Release(api,ref context,ref target);PublishRecovery("bluetooth-unconfirmed");proof.Reset();proofDeadline=0;lastSafe=-10000;nextProbe=now;
                    }
                    if(context!=IntPtr.Zero && (!valid||!ConnectionNoticeTracker.FreshObservation(lastSafe,watch.ElapsedMilliseconds,2100))){
                        Release(api,ref context,ref target);
                        proof.Reset();proofDeadline=0;
                        if(valid){valid=false;lastSafe=-10000;PublishRecovery("check-retry");nextProbe=now;status="裝置觀察逾期・已解除屏蔽，等待重新確認";}
                    }
                    if(!proofGate.Required && valid && !refresh && pending==null && LiveBluetooth() && context==IntPtr.Zero && ConnectionNoticeTracker.FreshObservation(lastSafe,watch.ElapsedMilliseconds,1000)){
                        status="正在確認 HP 內建鍵盤和指定外接鍵盤…";
                        context=api.Create();
                        if(context==IntPtr.Zero)throw new InvalidOperationException("Interception 驅動未載入、被阻擋或已被其他程式使用。");
                        target=FindDevice(api,context);
                        long confirmationStarted=watch.ElapsedMilliseconds;
                        Task<KeySwitch22.KeyboardInfo[]> confirmation=KeySwitch22.DeviceProbe.SnapshotSelectedAsync(new[]{internalId,externalId});
                        bool confirmed=false;
                        try{confirmed=confirmation.Wait(1200)&&confirmation.Status==TaskStatus.RanToCompletion&&ConnectionNoticeTracker.FreshObservation(confirmationStarted,watch.ElapsedMilliseconds,1200);}catch(AggregateException){}
                        if(!confirmed){
                            Release(api,ref context,ref target);PublishRecovery("check-retry");
                            valid=false;lastSafe=-10000;nextProbe=watch.ElapsedMilliseconds+700;
                            if(!confirmation.IsCompleted){pending=confirmation;started=confirmationStarted;obsolete=true;probeExpired=true;}
                            status="裝置確認暫時失敗・未啟用屏蔽，等待重試";
                            continue;
                        }
                        if(!ValidSnapshot(confirmation.Result)||!LiveBluetooth()||StopRequested()||
                           (Interlocked.CompareExchange(ref deviceRevision,0,0)!=revision||Interlocked.CompareExchange(ref topologyRevision,0,0)!=topology)){
                            Release(api,ref context,ref target);
                            if(StopRequested())break;
                            valid=false;lastSafe=-10000;nextProbe=watch.ElapsedMilliseconds+180;
                            continue;
                        }
                        lastSafe=confirmationStarted;valid=true;
                        int chosen=target;
                        Api.Predicate only=delegate(int d){return d==chosen?1:0;};
                        api.SetFilter(context,only,0xffff);
                        ushort first=api.GetFilter(context,target),accepted=first;
                        firstReadback=first;definedReadback=first;
                        // Zero is uncertainty, not success. Try the defined keyboard filter bits
                        // once after clearing, while both selected devices are still verified.
                        if(RequiresDefinedMaskRetry(first)){
                            api.SetFilter(context,only,0);
                            ushort cleared=api.GetFilter(context,target);
                            if(cleared!=0)throw new InvalidOperationException(
                                String.Format("屏蔽驗證失敗：ALL=0x{0:X4}，清除=0x{1:X4}。",first,cleared));
                            if(StopRequested())break;
                            if(Interlocked.CompareExchange(ref deviceRevision,0,0)!=revision||Interlocked.CompareExchange(ref topologyRevision,0,0)!=topology||!LiveBluetooth()||!StillTarget(api,context,target)){
                                Release(api,ref context,ref target);valid=false;lastSafe=-10000;nextProbe=now;continue;
                            }
                            api.SetFilter(context,only,0x007f);
                            accepted=api.GetFilter(context,target);definedReadback=accepted;
                            if(ClassifyFilterMask(accepted)=="partial"||(first!=0&&accepted==0))throw new InvalidOperationException(
                                String.Format("驅動拒絕完整屏蔽：ALL=0x{0:X4}，有效遮罩=0x{1:X4}。",first,accepted));
                        }
                        if(StopRequested())break;
                        for(int d=1;d<=10;d++){
                            if(d!=target&&api.GetFilter(context,d)!=0)
                                throw new InvalidOperationException("偵測到其他鍵盤過濾設定，已停止。");
                        }
                        if(Interlocked.CompareExchange(ref deviceRevision,0,0)!=revision)continue;
                        if(Interlocked.CompareExchange(ref topologyRevision,0,0)!=topology){Release(api,ref context,ref target);valid=false;lastSafe=-10000;nextProbe=now;continue;}
                        proof.Reset();
                        if(accepted==0){
                            // A context must prove itself, even after a previous context worked.
                            // Never leave an unverified filter running indefinitely.
                            blocked=false;
                            Interlocked.Exchange(ref deferGeneration,0);
                            Interlocked.Increment(ref proofGeneration);
                            Interlocked.Exchange(ref proofEndsAt,Stopwatch.GetTimestamp()+ProofWindowSeconds*Stopwatch.Frequency);
                            proofDeadline=watch.ElapsedMilliseconds+ProofWindowSeconds*1000;nextMaskCheck=watch.ElapsedMilliseconds+500;
                            awaitingProof=true;
                            status="下一步：請按下並放開筆電內建 A 鍵（尚未確認屏蔽）";
                            if(watch.ElapsedMilliseconds-lastProofPrompt>=5000){
                                notifications.Publish(new RecoveryNotification(++noticeSerial,"請驗證內建鍵盤","30 秒內按下並放開筆電內建 A 鍵。不要使用外接鍵盤。"));
                                lastProofPrompt=watch.ElapsedMilliseconds;
                            }
                        }else{
                            awaitingProof=false;blocked=true;proofDeadline=0;recoveryPending=false;
                            status=String.Format("外接鍵盤已確認連接・HP 內建鍵盤屏蔽中 (0x{0:X4})",accepted);
                            PublishProtection(watch.ElapsedMilliseconds);
                        }
                    }
                    if(blocked&&valid&&ConnectionNoticeTracker.FreshObservation(lastSafe,watch.ElapsedMilliseconds,2100)){
                        PublishProtection(watch.ElapsedMilliseconds);
                    }
                    if(context!=IntPtr.Zero){
                        if(awaitingProof&&watch.ElapsedMilliseconds>=nextMaskCheck){
                            nextMaskCheck=watch.ElapsedMilliseconds+500;
                            // Some drivers reflect the newly applied filter only later. Verify
                            // fresh device identity, live connection and all other mask states.
                            if(valid&&ConnectionNoticeTracker.FreshObservation(lastSafe,watch.ElapsedMilliseconds,2100)&&
                               LiveBluetooth()&&!StopRequested()&&StillTarget(api,context,target)&&
                               Interlocked.CompareExchange(ref deviceRevision,0,0)==revision&&
                               Interlocked.CompareExchange(ref topologyRevision,0,0)==topology){
                                ushort readback=api.GetFilter(context,target);
                                string state=ClassifyFilterMask(readback);
                                if(state=="partial")throw new InvalidOperationException("驅動延遲回讀只有部分屏蔽遮罩，已停止。");
                                if(state=="confirmed"){
                                    for(int other=1;other<=10;other++)if(other!=target&&api.GetFilter(context,other)!=0)
                                        throw new InvalidOperationException("偵測到其他鍵盤過濾設定，已停止。");
                                    awaitingProof=false;blocked=true;proofDeadline=0;proof.Reset();recoveryPending=false;
                                    status=String.Format("外接鍵盤已確認連接・HP 內建鍵盤屏蔽已確認 (0x{0:X4})",readback);
                                    PublishProtection(watch.ElapsedMilliseconds);
                                }
                            }
                        }
                        int d=api.Wait(context,40);
                        if(d>=1&&d<=20){
                            int n=api.Receive(context,d,stroke,1);
                            if(n>0){
                                bool changed=Interlocked.CompareExchange(ref deviceRevision,0,0)!=revision;
                                bool verified=(d==target&&StillTarget(api,context,d));
                                if(!verified||StopRequested()||changed||!LiveBluetooth()){
                                    // Forward everything not positively identified as the chosen keyboard.
                                    if(api.Send(context,d,stroke,1)!=1)
                                        throw new InvalidOperationException("驅動無法轉發非目標封包。");
                                    if(d==target&&!verified)throw new InvalidOperationException("內建鍵盤識別已變更，已停止。");
                                }else if(awaitingProof){
                                    // The already verified HP target must supply an exact physical
                                    // down/up pair, including the same extended-key identity.
                                    int code=(ushort)Marshal.ReadInt16(stroke,0);
                                    int state=(ushort)Marshal.ReadInt16(stroke,2);
                                    bool hadDown=proof.DownSeen;
                                    if(proof.Observe(code,state)){
                                        for(int other=1;other<=10;other++)if(other!=target&&api.GetFilter(context,other)!=0)
                                            throw new InvalidOperationException("偵測到其他鍵盤過濾設定，已停止。");
                                        proof.Reset();proofDeadline=0;awaitingProof=false;
                                        blocked=true;recoveryPending=false;
                                        status="外接鍵盤已確認連接・已驗證內建鍵盤實際輸入屏蔽";
                                        PublishProtection(watch.ElapsedMilliseconds);
                                    }else if(!hadDown&&proof.DownSeen){
                                        status="驗證中・已收到筆電內建鍵盤按下，請放開同一顆鍵";
                                    }
                                }
                                // Positively identified internal packets are discarded in memory.
                            }
                        }
                    }else{
                        if(proofGate.Required)status=valid?"等待重新驗證・點「重新驗證」即可；內建鍵盤已解除屏蔽":"等待重新驗證・接上指定外接鍵盤後點「重新驗證」";
                        else if(!valid && pending==null)status="等候指定外接鍵盤・內建鍵盤未屏蔽";
                        Thread.Sleep(40);
                    }
                }
                status=powerPause?"睡眠／喚醒或系統時間異常，已要求安全解除屏蔽；請手動重新啟用。":"已要求暫停鍵盤屏蔽";
            }catch(Exception e){terminalError=e.GetBaseException().Message;status="屏蔽已停止："+terminalError;}
            finally
            {
                string reason=powerPause?"power":StopRequested()?"pause":terminalError!=null?"auto-error":"device-check";
                bool published=false;
                if(api!=null){
                    try{
                        Release(api,ref context,ref target);
                        if(reason=="auto-error"&&recoveryPending){
                            recoveryPending=false;
                            notifications.Publish(new RecoveryNotification(++noticeSerial,"屏蔽已自動停止","已解除輸入屏蔽；"+terminalError,true));
                            published=true;
                        }else published=PublishRecovery(reason);
                        if(releaseFailed)status="解除屏蔽未確認，請重新開機並移除驅動。";
                        else if(powerPause)status="睡眠／喚醒安全暫停・請手動重新啟用";
                        else if(StopRequested())status="已暫停・內建鍵盤未屏蔽";
                    }catch{status="解除屏蔽未確認，請重新開機並移除驅動。";PublishFailure();}
                    api.Dispose();
                }
                if(!releaseFailed){
                    if(reason=="auto-error"&&!published)notifications.Publish(SessionEndMessage(++noticeSerial,reason,terminalError));
                    else if(!published&&(reason=="pause"||reason=="power"))notifications.Publish(SessionEndMessage(++noticeSerial,reason,""));
                }
                if(stroke!=IntPtr.Zero)Marshal.FreeHGlobal(stroke);
                UnsubscribePower();blocked=false;awaitingProof=false;proofGate.Reset();Interlocked.Exchange(ref proofEndsAt,0);running=false;
            }
        }

        private sealed class Api:IDisposable
        {
            [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true,ExactSpelling=true)]
            static extern IntPtr LoadLibraryExW(string path,IntPtr file,uint flags);
            [DllImport("kernel32.dll",CharSet=CharSet.Ansi,SetLastError=true,ExactSpelling=true)]
            static extern IntPtr GetProcAddress(IntPtr module,string name);
            [DllImport("kernel32.dll")]static extern bool FreeLibrary(IntPtr m);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate int Predicate(int d);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate IntPtr CreateFn();
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate void DestroyFn(IntPtr c);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate void SetFilterFn(IntPtr c,Predicate p,ushort mask);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate ushort GetFilterFn(IntPtr c,int d);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate int WaitFn(IntPtr c,uint ms);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate int StrokeFn(IntPtr c,int d,IntPtr s,uint n);
            [UnmanagedFunctionPointer(CallingConvention.Cdecl)] public delegate uint IdFn(IntPtr c,int d,IntPtr buffer,uint size);
            public readonly CreateFn Create;
            public readonly DestroyFn Destroy;
            public readonly SetFilterFn SetFilter;
            public readonly GetFilterFn GetFilter;
            public readonly WaitFn Wait;
            public readonly StrokeFn Receive,Send;
            private readonly IdFn Hardware;
            IntPtr module;
            T Bind<T>(string name) where T:class
            {
                IntPtr p=GetProcAddress(module,name);
                if(p==IntPtr.Zero)throw new EntryPointNotFoundException(name);
                return Marshal.GetDelegateForFunctionPointer(p,typeof(T)) as T;
            }
            public Api(string path)
            {
                if(!File.Exists(path))throw new FileNotFoundException("尚未安裝 Interception 驅動，請執行 DriverSetup.cmd。");
                if((File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0)throw new InvalidOperationException("驅動函式庫路徑安全檢查未通過。");
                using(var sha=SHA256.Create())using(var f=File.OpenRead(path))
                {
                    string digest=BitConverter.ToString(sha.ComputeHash(f)).Replace("-","");
                    if(!Eq(digest,"AB88164C11B1B48488772D4C3BFAA4509D5B0AE9DBC5A691DC4F96F0260443C8"))
                        throw new InvalidOperationException("Interception DLL 版本不符合已知官方 1.0.1 檔案雜湊。");
                }
                module=LoadLibraryExW(path,IntPtr.Zero,0x100|0x800);
                if(module==IntPtr.Zero)throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
                try{
                    Create=Bind<CreateFn>("interception_create_context");
                    Destroy=Bind<DestroyFn>("interception_destroy_context");
                    SetFilter=Bind<SetFilterFn>("interception_set_filter");
                    GetFilter=Bind<GetFilterFn>("interception_get_filter");
                    Wait=Bind<WaitFn>("interception_wait_with_timeout");
                    Send=Bind<StrokeFn>("interception_send");
                    Receive=Bind<StrokeFn>("interception_receive");
                    Hardware=Bind<IdFn>("interception_get_hardware_id");
                }catch{FreeLibrary(module);module=IntPtr.Zero;throw;}
            }
            public string[] HardwareIds(IntPtr c,int d)
            {
                var size=4096;IntPtr b=Marshal.AllocHGlobal(size);
                try{
                    var bytes=new byte[size];Marshal.Copy(bytes,0,b,size);
                    uint n=Hardware(c,d,b,(uint)size);
                    if(n==0||n>size)return new string[0];
                    Marshal.Copy(b,bytes,0,(int)n);
                    return Encoding.Unicode.GetString(bytes,0,(int)n).Split(new[]{'\0'},StringSplitOptions.RemoveEmptyEntries);
                }finally{Marshal.FreeHGlobal(b);}
            }
            public void Dispose(){if(module!=IntPtr.Zero){FreeLibrary(module);module=IntPtr.Zero;}}
        }
    }
}
