using System.Diagnostics;
using System.Text.Json;
using Ion.Platform;
using Ion.NativeBridge;
using System.Runtime.InteropServices;

static class W6Checks
{
    internal static void DiagnosticsAndLogs(string path)
    {
        if(Directory.Exists(path))throw new IOException("Use a fresh test directory.");
        var paths=new AppPaths(path);
        File.WriteAllText(paths.Settings,"PUBLIC-SETTINGS-SENTINEL");
        using var report=JsonDocument.Parse(Diagnostics.Snapshot(2,3,true));
        if(report.RootElement.GetProperty("panes").GetInt32()!=3 || report.RootElement.ToString().Contains("SENTINEL") || report.RootElement.ToString().Contains(path))throw new Exception("Diagnostic projection");
        string priorLanguage=UILanguage.Current;
        try
        {
            var entry=new SFTPEntry("PUBLIC-中文",12,null,0x4000);
            UILanguage.Current="en-US";var english=new SyncFailure("authentication");string englishLabel=entry.Label;
            UILanguage.Current="zh-CN";var chinese=new SyncFailure("authentication");
            if(english.Code!=chinese.Code || english.Message==chinese.Message || !english.Message.Contains("authentication"))throw new Exception("Localized error changed protocol identity");
            if(!englishLabel.StartsWith("[Directory]") || !entry.Label.StartsWith("[目录]") || !englishLabel.Contains(entry.Name) || !entry.Label.Contains(entry.Name))throw new Exception("Localized SFTP type altered remote name");
        }
        finally{UILanguage.Current=priorLanguage;}
        string payload=new('x',12000);
        for(int i=0;i<800;i++)paths.Log("bounded-test",new{value=payload});
        if(Directory.GetFiles(paths.Logs).Any(f=>new FileInfo(f).Length>1024*1024))throw new Exception("Log file limit");
        for(int i=0;i<12;i++)File.WriteAllText(Path.Combine(paths.Logs,$"app-old-{i}.jsonl"),"old");
        paths.Log("retention-check",new{passed=true});
        if(Directory.GetFiles(paths.Logs).Length>8)throw new Exception("Retention count");
        long before=Directory.GetFiles(paths.Logs).Sum(f=>new FileInfo(f).Length);paths.Log("oversized",new{value=new string('y',20000)});
        if(Directory.GetFiles(paths.Logs).Sum(f=>new FileInfo(f).Length)!=before)throw new Exception("Oversized event retained");
        Console.WriteLine("PASS W6 diagnostic whitelist, file bound, retention, oversized event rejection and localized error identity");
    }
    internal static void Soak(string dll,int minutes,string result,bool fast=false)
    {
        if(minutes<1 || minutes>120)throw new ArgumentOutOfRangeException(nameof(minutes));
        IntPtr library=NativeLibrary.Load(Path.GetFullPath(dll));NativeLibrary.SetDllImportResolver(typeof(Terminal).Assembly,(name,_,_)=>name=="ion-windows-core.dll"?library:IntPtr.Zero);
        var watch=Stopwatch.StartNew();int cycles=0;long baseline=0,peak=0;int initialHandles=0,maxHandles=0;
        try
        {
            while(watch.Elapsed.TotalMinutes<minutes)
            {
                using(var terminal=new Terminal(100,30))
                {
                    terminal.Feed("\u001b[32mW6 中文 😀 e\u0301\u001b[0m\r\n");
                    terminal.Start(LocalShell.Executable(false),LocalShell.Arguments(false),Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
                    string marker="W6_"+cycles;
                    terminal.Input(new{kind="key",text="echo "+marker});terminal.Input(new{key="enter"});
                    var deadline=Stopwatch.StartNew();bool found=false;
                    while(deadline.Elapsed.TotalSeconds<15)
                    {
                        var f=terminal.ReadFrame();for(int y=0;y<f.Rows;y++)if(string.Concat(f.Cells.Where(c=>c.Y==y).Select(c=>c.Text)).Trim()==marker){found=true;break;}
                        if(found)break;Thread.Sleep(20);
                    }
                    if(!found)
                    {
                        var failed=terminal.ReadFrame();var state=terminal.Poll();
                        File.WriteAllText(result+".failure.txt",JsonSerializer.Serialize(new{cycles,elapsed=watch.Elapsed.TotalSeconds,state.Running,state.IoError,state.OutputDone,screen=string.Join("\n",Enumerable.Range(0,failed.Rows).Select(y=>string.Concat(failed.Cells.Where(c=>c.Y==y).Select(c=>c.Text)).TrimEnd()))}));
                        throw new Exception("Exact ConPTY echo missing; public fixture snapshot retained");
                    }
                    for(int i=0;i<20;i++){terminal.Resize(i%2==0?80u:100u,30);_ = terminal.ReadFrame();}
                    terminal.Input(new{kind="key",text="exit 0"});terminal.Input(new{key="enter"});deadline.Restart();
                    while(terminal.Poll().Running==1 && deadline.Elapsed.TotalSeconds<10)Thread.Sleep(20);
                    if(terminal.Poll().Running!=0 || terminal.Poll().ExitCode!=0)throw new Exception("Child failed to exit");
                }
                cycles++;
                if(cycles%10==0)
                {
                    GC.Collect();GC.WaitForPendingFinalizers();using var p=Process.GetCurrentProcess();long memory=p.PrivateMemorySize64;int handles=p.HandleCount;
                    if(baseline==0){baseline=memory;initialHandles=handles;}peak=Math.Max(peak,memory);maxHandles=Math.Max(maxHandles,handles);
                    if(memory-baseline>128L*1024*1024 || handles-initialHandles>64)throw new Exception("Sustained resource growth exceeds bound");
                    Console.WriteLine(JsonSerializer.Serialize(new{minutes=watch.Elapsed.TotalMinutes,cycles,privateBytes=memory,handles}));
                }
                if(!fast)Thread.Sleep(1000);
            }
            File.WriteAllText(result,JsonSerializer.Serialize(new{passed=true,minutes=watch.Elapsed.TotalMinutes,cycles,baseline,peak,initialHandles,maxHandles,architecture=RuntimeInformation.ProcessArchitecture.ToString(),scope="Real ConPTY/core create-output-resize-exit-dispose; no GPU or GUI soak"}));
        }
        finally{NativeLibrary.Free(library);}
    }
}
