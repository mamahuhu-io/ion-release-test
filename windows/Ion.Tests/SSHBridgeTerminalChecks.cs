using System.Diagnostics;
using System.Text;
using Ion.NativeBridge;
using Ion.Platform;
using Ion.Platform.SSHBridge;

static class SSHBridgeTerminalChecks
{
    public static async Task RunFallback(int port,string pin,string mode)
    {
        int checks=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;Console.WriteLine("PASS startup fallback "+label);}
        using var session=new SSHSession([new(){Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=port,User="fixture"},Authentication="password",Password="PUBLIC-BRIDGE-FIXTURE"}],(key,_)=>Task.FromResult(key.Fingerprint==pin),(_,_)=>throw new Exception("Unexpected authentication"));
        await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
        Check(session.DirectoryInitialization==mode,"ordinary shell selected for "+mode);
        Check(session.RemoteDirectory.Current is{State:"disabled",Path:null},"fallback has no stale startup report or token");
        var listing=await session.ListDirectoryAsync(".").WaitAsync(TimeSpan.FromSeconds(15));Check(listing.Entries.Any(e=>e.Name=="hello.txt"),"fallback SSH retains working SFTP on the same session");
        session.Send(Encoding.UTF8.GetBytes("exit 5\r"));await session.Completion.WaitAsync(TimeSpan.FromSeconds(15));
        Check(session.ExitCode==5&&SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"ordinary shell exit status and resources preserved");
        Console.WriteLine($"PASS startup fallback {checks} checks");
    }
    public static async Task Run(int port,string pin,string root)
    {
        if(Directory.Exists(root))throw new IOException("Fresh directory required.");Directory.CreateDirectory(root);int checks=0;
        void Check(bool value,string label){if(!value)throw new Exception(label);checks++;Console.WriteLine("PASS P4c "+label);}
        SSHSession Connect(TimeSpan? timeout=null)=>new([new(){Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=port,User="fixture"},Authentication="password",Password="PUBLIC-BRIDGE-FIXTURE"}],(key,_)=>Task.FromResult(key.Fingerprint==pin),(_,_)=>throw new Exception("Unexpected credentials"),keepaliveSeconds:2,receiveTimeout:timeout);
        using var context=new RemoteFileContext();using var terminal=new Terminal(120,36);
        SSHSession? remote=null;
        await using var broker=new SSHBridgeRegistration(context,Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe"),terminal.ContainsProcess,(_,_)=>Task.FromResult(remote=Connect()));
        var profile=new ShellProfile{Executable=LocalShell.Executable(true),Arguments=["-NoLogo","-NoProfile"],Directory=root};
        terminal.Start(profile.Executable,ShellIntegration.Arguments(profile),root,ShellIntegration.BridgeEnvironment(profile,broker.Endpoint,Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe")));
        string Frame(){terminal.Poll();return string.Join("\n",terminal.ReadFrame().Cells.GroupBy(c=>c.Y).OrderBy(g=>g.Key).Select(g=>string.Concat(g.OrderBy(c=>c.X).Select(c=>c.Text))));}
        async Task Until(Func<bool> predicate,string label,int seconds=45)
        {var end=DateTime.UtcNow.AddSeconds(seconds);while(DateTime.UtcNow<end){Frame();if(predicate())return;await Task.Delay(30);}File.WriteAllText(Path.Combine(root,"failure-frame.txt"),Frame());throw new TimeoutException(label);}
        void Command(string text){if(!terminal.Input(new{kind="key",text}))throw new IOException("Input queue full");terminal.Input(new{key="enter"});}
        await Until(()=>Frame().Contains("PS "),"PowerShell startup",90);
        Command("ssh --ion-vault fixture; Write-Host ('P4_STRESS_'+'END='+$LASTEXITCODE)");await Until(()=>context.Current?.Session==remote&&remote?.Ready.IsCompletedSuccessfully==true,"managed bridge ready");
        var session=remote!;Command(session.RemoteDirectory.PrepareShellCommand());await Until(()=>session.RemoteDirectory.Current.State=="ready","long temporary setup through ConPTY");
        string home=session.RemoteDirectory.Current.Path!;
        Check(session.RemoteDirectory.Current.Path!.StartsWith('/'),"long setup command crosses PowerShell/helper/ConPTY and arms real Bash");
        Command("printf 'P4_%s\\n' '中文😀é' ");await Until(()=>Frame().Normalize().Contains("P4_中文😀é".Normalize()),"Unicode and combining characters");Check(true,"UTF8 CJK emoji and combining text roundtrip through real PTY");
        terminal.Input(new{kind="paste",text="printf 'P4_%s\\n' PASTE_UNICODE_中文😀"});terminal.Input(new{key="enter"});await Until(()=>Frame().Contains("P4_PASTE_UNICODE_中文😀"),"bracketed paste");Check(true,"bracketed paste executes once with Unicode");
        Command("sleep 30");await Task.Delay(200);terminal.Input(new{kind="key",key="key_c",text="c",mods=2});await Until(()=>session.RemoteDirectory.Current.State=="ready","Ctrl+C returns outer prompt");Check(true,"Ctrl+C interrupts remote command and restores outer prompt report");
        Command("/opt/homebrew/bin/bash --noprofile --norc -i");Command("printf 'P4_%s\\n' CHILD_READY");await Until(()=>Frame().Contains("P4_CHILD_READY"),"nested shell ready");
        Check(session.RemoteDirectory.Current.Path==null&&ReferenceEquals(context.Current?.Session,session),"nested shell does not inherit reporting or replace SFTP session");
        Command("printf '\\033]7;file://unrelated/wrong\\007'; printf 'P4_%s\\n' NESTED_OSC");await Until(()=>Frame().Contains("P4_NESTED_OSC"),"unscoped OSC from nested shell");Check(session.RemoteDirectory.Current.Path==null,"nested OSC7 cannot redirect outer file context");
        Command("exit");await Until(()=>session.RemoteDirectory.Current.Path==home,"outer prompt after nested shell");Check(true,"exiting nested shell resumes only original hook");
        Command($"/usr/bin/ssh -F none -oIdentitiesOnly=yes -oIdentityAgent=none -oStrictHostKeyChecking=yes -oGlobalKnownHostsFile=/dev/null -oUserKnownHostsFile=\"$ION_FIXTURE_KNOWN\" -i \"$ION_FIXTURE_KEY\" -p {port} fixture@127.0.0.1");
        Command("printf 'P4_%s\\n' NESTED_SSH");await Until(()=>Frame().Contains("P4_NESTED_SSH"),"actual nested SSH");Check(session.RemoteDirectory.Current.Path==null&&ReferenceEquals(context.Current?.Session,session),"actual nested OpenSSH leaves outer binding unchanged and tracking paused");
        Command("exit");await Until(()=>session.RemoteDirectory.Current.Path==home,"exit nested SSH");
        Command("/opt/homebrew/bin/tmux -L \"$ION_FIXTURE_TMUX\" -f /dev/null new-session -s ion '/opt/homebrew/bin/bash --noprofile --norc -i'");
        Command("printf 'P4_%s\\n' TMUX_READY");await Until(()=>Frame().Contains("P4_TMUX_READY"),"actual tmux ready");Check(session.RemoteDirectory.Current.Path==null,"actual tmux does not inherit outer reporting");
        Command(session.RemoteDirectory.PrepareShellCommand());await Until(()=>Frame().Contains("directory reporting is disabled inside tmux/screen."),"hook refuses inside tmux");Check(session.RemoteDirectory.Current.Path==null,"explicit setup inside tmux refuses hooks even when tmux filters OSC");
        Command("exit");await Until(()=>Frame().Contains("[exited]"),"exit tmux");
        // Rearm invalidated the old token deliberately; user must rerun the new command outside tmux.
        Command(session.RemoteDirectory.PrepareShellCommand());await Until(()=>session.RemoteDirectory.Current.Path==home,"rearm outer after tmux");Check(true,"outer shell can rearm after explicit tmux refusal");
        Command("printf 'P4_%s\\n' BEFORE_TUI; /usr/bin/vim -Nu NONE -n -i NONE -X --noplugin -c 'call setline(1, \"P4_TUI 中文😀\")'");
        await Until(()=>Frame().Split('\n')[0].TrimEnd()=="P4_TUI 中文😀","real Vim alternate screen");Check(!Frame().Contains("P4_BEFORE_TUI")&&session.RemoteDirectory.Current.Path==null,"real Vim replaces primary screen and suspends directory hints");
        terminal.Resize(97,29);await Task.Delay(250);terminal.Input(new{kind="key",key="arrow_right"});terminal.Input(new{kind="key",key="escape"});Command(":q!");
        await Until(()=>session.RemoteDirectory.Current.State=="ready"&&Frame().Contains("P4_BEFORE_TUI"),"Vim exit restores primary screen");Check(true,"Vim cursor key resize and escape restore primary screen and shell");
        Command("yes P4_FLOOD | head -c 8388608; printf '\\nP4_%s\\n' FLOOD_DONE");await Until(()=>Frame().Contains("P4_FLOOD_DONE"),"8 MiB output tail",90);Check(true,"8 MiB bridge output reaches tail and remains usable");
        Command("exit 7");await Until(()=>context.Current==null&&Frame().Contains("P4_STRESS_END=7"),"bridge exit code");Check(true,"exit status preserved and local PowerShell restored");
        using(var pressured=Connect(TimeSpan.FromSeconds(3.2)))
        {
            await pressured.Ready;pressured.Send(Encoding.UTF8.GetBytes("yes P4_BOUND | head -c 8388608\r"));
            var end=DateTime.UtcNow.AddSeconds(15);while(pressured.BufferedOutputBytes<4*1024*1024&&DateTime.UtcNow<end)await Task.Delay(20);
            Check(pressured.BufferedOutputBytes is >=4*1024*1024 and <=4*1024*1024+65536,"unread SSH output hits bounded 4 MiB backpressure");
            await pressured.ListDirectoryAsync(".").WaitAsync(TimeSpan.FromSeconds(10));pressured.Resize(101,31);await Task.Delay(4000);
            Check(pressured.Running,"SFTP and resize progress under backpressure without false receive timeout");
            var watch=Stopwatch.StartNew();pressured.Dispose();await pressured.Completion.WaitAsync(TimeSpan.FromSeconds(4));Check(watch.Elapsed<TimeSpan.FromSeconds(4),"cancel drains backpressured SSH session promptly");
        }
        using(var stalled=Connect(TimeSpan.FromSeconds(3.2)))
        {
            await stalled.Ready;stalled.Send(Encoding.UTF8.GetBytes("printf 'stall:%s' \"$ION_FIXTURE_ID\" > \"$ION_FIXTURE_CONTROL\"\r"));
            await stalled.Completion.WaitAsync(TimeSpan.FromSeconds(12));Check(stalled.Status.Contains("stopped responding",StringComparison.Ordinal)&&!stalled.Running,"fixture packet-read stall triggers bounded receive timeout");
            Check(stalled.RemoteDirectory.Current.State=="closed","network timeout clears directory lifecycle");
        }
        using(var fresh=Connect())
        {
            await fresh.Ready;if(fresh.DirectoryInitialization=="automatic")await Until(()=>fresh.RemoteDirectory.Current.State=="ready","fresh automatic report");Check(fresh.DirectoryInitialization=="automatic"?fresh.RemoteDirectory.Current.Path==home:fresh.RemoteDirectory.Current is {State:"disabled",Path:null},"reconnect creates independent directory tracker with fresh startup");
            fresh.Send(Encoding.UTF8.GetBytes("exit 0\r"));await fresh.Completion.WaitAsync(TimeSpan.FromSeconds(10));Check(fresh.ExitCode==0,"fresh connection works after previous transport stall");
        }
        await Until(()=>SSHSession.ActiveNativeSessions==0,"all native SSH sessions released");Check(SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"all native SSH and file resources return to zero");
        Console.WriteLine($"PASS P4c {checks} checks");
    }
}
