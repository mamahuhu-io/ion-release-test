using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;

static class Program
{
    [StructLayout(LayoutKind.Sequential)] public struct State { public uint Running, ExitCode, IoError, OutputDone; }
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Create(uint c, uint r, out ulong h);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Destroy(ulong h);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Bytes(ulong h, IntPtr p, nuint n);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Read(ulong h, IntPtr p, nuint n, out nuint size);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Resize(ulong h, uint c, uint r);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Poll(ulong h, out State state);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] delegate int Close(ulong h);
    [DllImport("kernel32.dll")] static extern bool GetProcessHandleCount(IntPtr process, out uint count);
    static Create create = null!; static Destroy destroy = null!; static Bytes start = null!, write = null!; static Read read = null!; static Resize resize = null!; static Poll poll = null!; static Close close = null!;
    static string child = "";
    static readonly List<object> results = new();
    static void Check(bool ok, string message) { if (!ok) throw new Exception(message); }
    static T Export<T>(IntPtr dll, string name) where T : Delegate => Marshal.GetDelegateForFunctionPointer<T>(NativeLibrary.GetExport(dll, "ion_core_" + name));
    static int Send(Bytes fn, ulong h, byte[] bytes)
    {
        IntPtr p = Marshal.AllocHGlobal(Math.Max(1, bytes.Length));
        try { Marshal.Copy(bytes, 0, p, bytes.Length); return fn(h, p, (nuint)bytes.Length); }
        finally { Marshal.FreeHGlobal(p); }
    }
    static void Input(ulong h, string text) => Check(Send(write, h, Encoding.UTF8.GetBytes(text)) == 0, "write input");
    static string Snapshot(ulong h)
    {
        int rc = read(h, IntPtr.Zero, 0, out nuint n);
        Check(rc == 0 || rc == 4, "snapshot size");
        for (int retry = 0; retry < 5; retry++)
        {
            IntPtr p = Marshal.AllocHGlobal(checked((int)n + 4096));
            try
            {
                rc = read(h, p, n + 4096, out nuint written);
                if (rc == 4) { n = written; continue; }
                Check(rc == 0, "snapshot read");
                byte[] data = new byte[(int)written]; Marshal.Copy(p, data, 0, data.Length); return Encoding.UTF8.GetString(data);
            }
            finally { Marshal.FreeHGlobal(p); }
        }
        throw new Exception("snapshot kept changing");
    }
    static void Until(ulong h, string text, int timeout = 12000)
    {
        var timer = Stopwatch.StartNew();
        while (timer.ElapsedMilliseconds < timeout)
        {
            if (Snapshot(h).Contains(text, StringComparison.Ordinal)) return;
            Check(poll(h, out var state) == 0, "poll while waiting");
            if (state.IoError != 0) throw new Exception("session IO error " + state.IoError);
            Thread.Sleep(25);
        }
        throw new Exception("Timed out waiting for marker: " + text + "\n" + Snapshot(h));
    }
    static ulong Launch(string exe, string[] argv, string? cwd = null, object[]? env = null)
    {
        Check(create(100, 30, out ulong h) == 0, "create surface");
        byte[] json = JsonSerializer.SerializeToUtf8Bytes(new { executable = exe, argv, cwd, env = env ?? Array.Empty<object>() });
        int rc = Send(start, h, json);
        if (rc != 0) { destroy(h); throw new Exception("launch failed " + rc + " " + exe); }
        return h;
    }
    static uint WaitExit(ulong h, int timeout = 10000)
    {
        var timer = Stopwatch.StartNew();
        do
        {
            Check(poll(h, out var state) == 0, "poll exit");
            if (state.Running == 0) return state.ExitCode;
            Thread.Sleep(20);
        } while (timer.ElapsedMilliseconds < timeout);
        throw new Exception("process exit timeout");
    }
    static void Case(string name, Action action)
    {
        var time = Stopwatch.StartNew(); action();
        results.Add(new { name, passed = true, elapsedMs = time.ElapsedMilliseconds });
        Console.WriteLine("PASS " + name);
    }
    static void Soak()
    {
        for(int i=0;i<100;i++){ulong h=Launch(child,new[]{"delay259"});Check(destroy(h)==0,"100 cycle destroy");}
        Console.WriteLine("PASS 100 create/start/destroy cycles");
        GetProcessHandleCount(Process.GetCurrentProcess().Handle,out uint baseline);
        ulong left=Launch(child,new[]{"soak"}),right=Launch(child,new[]{"soak"});
        Until(left,"SOAK");Until(right,"SOAK");
        var timer=Stopwatch.StartNew();int samples=0;
        var cpu=Process.GetCurrentProcess().TotalProcessorTime;
        try {
            while(timer.Elapsed.TotalMinutes<30) {
                Check(poll(left,out var l)==0 && l.Running==1 && l.IoError==0,"left live");
                Check(poll(right,out var r)==0 && r.Running==1 && r.IoError==0,"right live");
                string a=Snapshot(left),b=Snapshot(right);Check(a.Contains("SOAK") && b.Contains("SOAK"),"both advancing");
                if(samples%10==0) {resize(left,(uint)(80+samples%3*10),24);resize(right,90,(uint)(24+samples%4));}
                if(samples%60==0)Console.WriteLine(JsonSerializer.Serialize(new{elapsedSeconds=timer.Elapsed.TotalSeconds,samples,workingSet=Process.GetCurrentProcess().WorkingSet64,handles=Process.GetCurrentProcess().HandleCount}));
                samples++;Thread.Sleep(1000);
            }
        } finally {destroy(left);destroy(right);}
        Thread.Sleep(500);GetProcessHandleCount(Process.GetCurrentProcess().Handle,out uint after);Check(after<=baseline+8,"soak handle growth");
        Console.WriteLine(JsonSerializer.Serialize(new{passed=true,minutes=timer.Elapsed.TotalMinutes,samples,baseline,after,cpuSeconds=(Process.GetCurrentProcess().TotalProcessorTime-cpu).TotalSeconds,workingSet=Process.GetCurrentProcess().WorkingSet64}));
    }
    static void Main(string[] args)
    {
        Check(args.Length == 2 || args.Length == 3, "DLL and child absolute paths required");
        child = Path.GetFullPath(args[1]);
        IntPtr dll = NativeLibrary.Load(Path.GetFullPath(args[0]), typeof(Program).Assembly, DllImportSearchPath.System32 | DllImportSearchPath.UseDllDirectoryForDependencies);
        try
        {
            create=Export<Create>(dll,"surface_create"); destroy=Export<Destroy>(dll,"surface_destroy"); start=Export<Bytes>(dll,"session_start"); write=Export<Bytes>(dll,"session_write"); read=Export<Read>(dll,"surface_read"); resize=Export<Resize>(dll,"surface_resize"); poll=Export<Poll>(dll,"session_poll"); close=Export<Close>(dll,"session_close");
            if(args.Length==3 && args[2]=="soak") { Soak(); return; }
            string cmd = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
            string ps = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe");
            Case("Unicode argv, empty args, quotes, trailing slash, cwd and environment", () => {
                string work = Path.Combine(Path.GetTempPath(), "Ion-W1c", "参数 空间"); Directory.CreateDirectory(work);
                string[] values = { "", "a b", "a\"b", @"C:\space dir\", "中文", "tail\\", "\\\"" };
                ulong h=Launch(child, new[]{"argv"}.Concat(values).ToArray(), work, new object[]{new {name="ION_W1C_TEST",value="环境值"}});
                try {
                    Until(h,"ARGV_DONE"); Check(WaitExit(h)==37,"exit 37"); string text=Snapshot(h);
                    foreach(var value in values) Check(text.Contains("["+Encoding.UTF8.GetByteCount(value)+":"+value+"]"),"argv roundtrip: "+value);
                    Check(text.Contains("参数 空间") && text.Contains("环境值"),"cwd/environment");
                } finally { Check(destroy(h)==0,"destroy argv"); }
            });
            Case("nonblocking poll and exit code 259", () => {
                ulong h=Launch(child,new[]{"delay259"});
                try { var timer=Stopwatch.StartNew(); Check(poll(h,out var s)==0 && s.Running==1,"running");Check(timer.ElapsedMilliseconds<500,"poll blocked");Check(WaitExit(h)==259,"259 is a real exit code"); }
                finally { destroy(h); }
            });
            Case("cmd interactive input, Ctrl+C and exit", () => {
                ulong h=Launch(cmd,new[]{"/D","/Q"});
                try { Input(h,"echo CMD_READY\r"); Until(h,"CMD_READY"); Input(h,"ping -n 30 127.0.0.1 >nul\r"); Thread.Sleep(500); Input(h,"\u0003"); Thread.Sleep(300); Input(h,"echo CMD_AFTER_INTERRUPT\r");Until(h,"CMD_AFTER_INTERRUPT"); Input(h,"exit 23\r");Check(WaitExit(h)==23,"cmd exit"); }
                finally { destroy(h); }
            });
            Case("PowerShell interactive input, Ctrl+C and exit", () => {
                ulong h=Launch(ps,new[]{"-NoLogo","-NoProfile"});
                try { Input(h,"Write-Output 'PS_READY'\r"); Until(h,"PS_READY",20000); Input(h,"Start-Sleep -Seconds 30\r");Thread.Sleep(700);Input(h,"\u0003");Thread.Sleep(300);Input(h,"Write-Output 'PS_AFTER_INTERRUPT'\r");Until(h,"PS_AFTER_INTERRUPT");Input(h,"exit 19\r");Check(WaitExit(h)==19,"PowerShell exit"); }
                finally { destroy(h); }
            });
            Case("ConPTY resize observed by child", () => {
                ulong h=Launch(child,new[]{"size"});
                try { Until(h,"SIZE:100x30"); Check(resize(h,72,18)==0,"resize72x18");Input(h,"\r");Until(h,"SIZE:72x18");Input(h,"q\r");Check(WaitExit(h)==0,"size exit"); }
                finally { destroy(h); }
            });
            Case("close during continuous output and kill child tree", () => {
                ulong h=Launch(child,new[]{"flood"});
                try {
                    Until(h,"CHILD_PID:");string text=Snapshot(h);var m=System.Text.RegularExpressions.Regex.Match(text,@"CHILD_PID:(\d+)");Check(m.Success,"child pid");int pid=int.Parse(m.Groups[1].Value);
                    Thread.Sleep(200);var timer=Stopwatch.StartNew();Check(close(h)==0,"close flood");Check(timer.ElapsedMilliseconds<6000,"close blocked");
                    bool exited;try{exited=Process.GetProcessById(pid).HasExited;}catch(ArgumentException){exited=true;}Check(exited,"child leaked");Check(close(h)==0,"idempotent close");
                } finally { destroy(h); }
            });
            Case("20 create/start/destroy cycles and handle baseline", () => {
                uint count=0;GetProcessHandleCount(Process.GetCurrentProcess().Handle,out count);
                for(int i=0;i<20;i++){ulong h=Launch(child,new[]{"delay259"}); Check(destroy(h)==0,"cycle destroy");Check(destroy(h)==2,"stale destroy");}
                Thread.Sleep(500);GetProcessHandleCount(Process.GetCurrentProcess().Handle,out uint after);Check(after<=count+6,"handle growth "+count+" -> "+after);
            });
            Case("concurrent close, input, resize, poll and destroy",()=>{
                for(int round=0;round<16;round++){
                    ulong h=Launch(child,new[]{"flood"});
                    var work=Task.Run(()=>{for(int i=0;i<60;i++){int rc=Send(write,h,new byte[]{3});Check(rc==0||rc==1||rc==2||rc==7||rc==9,"race write status");rc=resize(h,(uint)(80+i%4),24);Check(rc==0||rc==2||rc==7||rc==9,"race resize status");rc=poll(h,out _);Check(rc==0||rc==1||rc==2||rc==7||rc==9,"race poll status");}});
                    var closing=Task.Run(()=>{int rc=close(h);Check(rc==0||rc==2||rc==9,"race close status");});
                    int result=destroy(h);work.Wait();closing.Wait();if(result==9)result=destroy(h);Check(result==0||result==2,"race destroy");Check(destroy(h)==2,"race stale handle");
                }
            });
            Case("failed launch and malformed options cleanup", () => {
                Check(create(80,24,out ulong h)==0,"create invalid");
                try {Check(Send(start,h,Encoding.UTF8.GetBytes("{}"))==1,"bad json");var data=JsonSerializer.SerializeToUtf8Bytes(new{executable="C:\\not-existing-ion-w1c.exe"});Check(Send(start,h,data)==7,"missing exe");}
                finally{destroy(h);}
            });
            Console.WriteLine(JsonSerializer.Serialize(new {passed=true,architecture=RuntimeInformation.ProcessArchitecture.ToString(),cases=results}));
        }
        finally { NativeLibrary.Free(dll); }
    }
}
