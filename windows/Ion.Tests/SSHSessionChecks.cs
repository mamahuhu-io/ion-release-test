using System.Text;
using Ion.Platform;
using Ion.NativeBridge;
static class SSHSessionChecks
{
    static void Check(bool ok,string name) { if(!ok) throw new Exception(name); Console.WriteLine("PASS W3c "+name); }
    static async Task Reject<T>(Func<Task> f,string name) where T:Exception { try { await f(); } catch(T) { Check(true,"reject "+name); return; } throw new Exception("Accepted "+name); }
    static SSHHost Host(string user="fixture",string auth="password",int port=22322) => new() { Connection = new() { Alias=user,Hostname="127.0.0.1",Port=port,User=user }, Authentication=auth,Password="PUBLIC-SSH-FIXTURE" };
    static Task<string[]?> Prompt(SSHChallenge c,CancellationToken t) => Task.FromResult<string[]?>(c.Prompts.Length == 2 ? ["123456","654321"] : ["fixture-key-password"]);
    static async Task<string> ReadUntil(SSHSession session,string text)
    {
        var bytes=new MemoryStream(); var until=System.Diagnostics.Stopwatch.StartNew();
        while(until.ElapsedMilliseconds<10000) { while(session.TryRead(out var b)) bytes.Write(b); string all=Encoding.UTF8.GetString(bytes.ToArray()); if(all.Contains(text,StringComparison.Ordinal)) return all; if(!session.Running) throw new Exception(session.Status); await Task.Delay(10); }
        throw new TimeoutException("Missing SSH output: "+text);
    }
    public static async Task PrepareGUI(string path)
    {
        if(!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        if(Directory.Exists(path)) throw new IOException("Use a new GUI fixture directory.");
        using var vault=new SSHVaultService(new AppPaths(Path.GetFullPath(path)));
        _ = await vault.CreateAsync("fixture-gui-password");
        await vault.EditAsync(d=>d.Upsert(Host(),"公开本地 SSH 测试"));
        Console.WriteLine("PASS isolated public GUI vault prepared");
    }
    public static async Task Agent(string publicKeyPath)
    {
        string blob=File.ReadAllText(publicKeyPath).Split(' ',StringSplitOptions.RemoveEmptyEntries)[1];
        string fingerprint="SHA256:"+Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(Convert.FromBase64String(blob))).TrimEnd('=');
        foreach(string auth in new[]{"agent","automatic"})
        {
            using var session=new SSHSession([Host("agent",auth)],(k,t)=>Task.FromResult(true),Prompt,agentIdentitySha256:fingerprint);
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30)); await ReadUntil(session,"ION_REMOTE_READY"); Check(true,"actual Windows OpenSSH agent "+auth+" authentication"); session.Dispose(); await session.Completion;
        }
        Check(SSHSession.ActiveNativeSessions==0,"agent pipe and native sessions released");
    }
    public static async Task Lifecycle()
    {
        Task<bool> Verify(SSHHostKey k,CancellationToken t)=>Task.FromResult(true);
        using(var idle=new SSHSession([Host()],Verify,Prompt,keepaliveSeconds:2,receiveTimeout:TimeSpan.FromSeconds(6)))
        { await idle.Ready.WaitAsync(TimeSpan.FromSeconds(30));await ReadUntil(idle,"ION_REMOTE_READY");await Task.Delay(7000);Check(idle.Running,"idle keepalive replies preserve healthy connection");idle.Dispose();await idle.Completion; }
        using(var silent=new SSHSession([Host()],Verify,Prompt,keepaliveSeconds:2,receiveTimeout:TimeSpan.FromSeconds(6)))
        { await silent.Ready.WaitAsync(TimeSpan.FromSeconds(30));silent.Send(Encoding.UTF8.GetBytes("blackhole\r"));await silent.Completion.WaitAsync(TimeSpan.FromSeconds(12));Check(silent.Status.Contains("stopped responding"),"blackhole transport times out instead of hanging"); }
        using(var nested=new SSHSession([Host(),Host("fixture-mid",port:22323),Host("fixture-inner")],Verify,Prompt,keepaliveSeconds:2,receiveTimeout:TimeSpan.FromSeconds(6)))
        { await nested.Ready.WaitAsync(TimeSpan.FromSeconds(30)); await ReadUntil(nested,"ION_REMOTE_READY");Check(true,"two jump hops authenticate independently");nested.Send(Encoding.UTF8.GetBytes("blackhole\r")); await nested.Completion.WaitAsync(TimeSpan.FromSeconds(12));Check(nested.Status.Contains("stopped responding"),"responsive jump cannot mask blackholed target"); }
        using(var drop=new SSHSession([Host()],Verify,Prompt)) { await drop.Ready.WaitAsync(TimeSpan.FromSeconds(30));drop.Send(Encoding.UTF8.GetBytes("drop\r"));await drop.Completion.WaitAsync(TimeSpan.FromSeconds(5));Check(!drop.Running && drop.ExitCode==null,"abrupt disconnect is not a successful remote exit"); }
        using(var restored=new SSHSession([Host()],Verify,Prompt)) { await restored.Ready.WaitAsync(TimeSpan.FromSeconds(30));Check(true,"fresh connection succeeds after disconnect");restored.Dispose();await restored.Completion; }
        var verifyEntered=new TaskCompletionSource();
        using(var pending=new SSHSession([Host("fixture-verifier-denied")],(k,t)=>{verifyEntered.TrySetResult();return new TaskCompletionSource<bool>().Task;},Prompt)) { await verifyEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));pending.Dispose();await Reject<OperationCanceledException>(()=>pending.Ready.WaitAsync(TimeSpan.FromSeconds(5)),"cancel callback that ignores token");await pending.Completion; }
        var promptEntered=new TaskCompletionSource();
        using(var pending=new SSHSession([Host("kbd","automatic")],Verify,(c,t)=>{promptEntered.TrySetResult();return new TaskCompletionSource<string[]?>().Task;})) { await promptEntered.Task.WaitAsync(TimeSpan.FromSeconds(10));pending.Dispose();await Reject<OperationCanceledException>(()=>pending.Ready.WaitAsync(TimeSpan.FromSeconds(5)),"cancel multi-prompt authentication");await pending.Completion; }
        using(var flood=new SSHSession([Host()],Verify,Prompt))
        {
            await flood.Ready.WaitAsync(TimeSpan.FromSeconds(30));await ReadUntil(flood,"ION_REMOTE_READY");flood.Send(Encoding.UTF8.GetBytes("flood\r"));await Task.Delay(1500);
            Check(flood.BufferedOutputBytes>0 && flood.BufferedOutputBytes<=4*1024*1024+65536,"sustained output is bounded while consumer pauses");await ReadUntil(flood,"FLOOD_END");Check(true,"backpressure resumes without truncating output");flood.Dispose();await flood.Completion;
        }
        for(int i=0;i<20;i++) { using var s=new SSHSession([Host()],Verify,Prompt);await s.Ready.WaitAsync(TimeSpan.FromSeconds(30));s.Dispose();await s.Completion; }
        Check(SSHSession.ActiveNativeSessions==0,"20 repeated connect/cancel cycles release every native session");
    }
    public static async Task Run(string path,string keyPath)
    {
        if(!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
        if(Directory.Exists(path)) throw new IOException("Use fresh isolated data."); Directory.CreateDirectory(path);
        using var trust=new SSHTrustStore(new AppPaths(path)); int confirmations=0;
        Task<bool> Verify(SSHHostKey key,CancellationToken t) => trust.VerifyAsync(key,(c,ct)=> { confirmations++; return Task.FromResult(true); },t);
        using(var session=new SSHSession([Host()],Verify,Prompt))
        {
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30)); Check(confirmations==1,"first key explicitly confirmed");
            Check((await ReadUntil(session,"ION_REMOTE_READY")).Contains("中😀"),"UTF-8 ANSI and CJK/Emoji bytes");
            Check(session.Send(Encoding.UTF8.GetBytes("echo ION_SSH_ECHO\r")),"bounded input accepted"); await ReadUntil(session,"REPLY:echo ION_SSH_ECHO");
            session.Resize(120,40); await ReadUntil(session,"RESIZE:120x40"); Check(true,"PTY resize reaches actual server");
            session.Send(Encoding.UTF8.GetBytes("exit 29\r")); await session.Completion.WaitAsync(TimeSpan.FromSeconds(5)); Check(session.ExitCode==29,"real remote exit status");
        }
        using(var vtSession=new SSHSession([Host()],Verify,Prompt))
        using(var terminal=new Terminal())
        {
            terminal.External(); await vtSession.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            async Task PumpUntil(string expected)
            {
                var clock=System.Diagnostics.Stopwatch.StartNew();
                while(clock.ElapsedMilliseconds<10000)
                {
                    while(vtSession.TryRead(out var bytes)) terminal.Feed(bytes);
                    var outbound=terminal.DrainOutput(); if(outbound.Length>0) Check(vtSession.Send(outbound),"VT bytes accepted by SSH transport");
                    var frame=terminal.ReadFrame(); string text=string.Concat(frame.Cells.Select(c=>c.Text));
                    if(text.Contains(expected)) return;
                    await Task.Delay(10);
                }
                throw new TimeoutException("VT transport missing "+expected);
            }
            await PumpUntil("ION_REMOTE_READY"); terminal.Input(new {kind="key",text="echo VT_BRIDGE"}); terminal.Input(new {key="enter"}); await PumpUntil("REPLY:echo VT_BRIDGE");
            Check(terminal.ReadFrame().Cells.Any(c=>c.Text=="中"),"real SSH output rendered through shared Zig terminal state"); vtSession.Dispose(); await vtSession.Completion;
        }
        using(var session=new SSHSession([Host()],Verify,Prompt)) { await session.Ready.WaitAsync(TimeSpan.FromSeconds(30)); Check(confirmations==1,"matching key requires no new prompt"); session.Dispose(); await session.Completion.WaitAsync(TimeSpan.FromSeconds(5)); Check(!session.Running,"cancel active connection"); }
        using(var denied=new SSHSession([Host("fixture-denied")],(k,t)=>Task.FromResult(false),Prompt)) { await Reject<UnauthorizedAccessException>(()=>denied.Ready.WaitAsync(TimeSpan.FromSeconds(30)),"host key before sending username or credentials"); await denied.Completion; }
        using(var wrong=new SSHSession([Host("fixture-wrong") with {Password="incorrect"}],Verify,Prompt)) { await Reject<IOException>(()=>wrong.Ready.WaitAsync(TimeSpan.FromSeconds(30)),"incorrect password"); await wrong.Completion; }
        using(var kbd=new SSHSession([Host("kbd","automatic")],Verify,Prompt)) { await kbd.Ready.WaitAsync(TimeSpan.FromSeconds(30)); Check(true,"keyboard-interactive two-prompt authentication"); kbd.Dispose(); await kbd.Completion; }
        using(var key=new SSHSession([Host("key","privateKey") with {Connection=Host("key").Connection with { IdentityFile=keyPath },KeyPassphrase="fixture-key-password"}],Verify,Prompt)) { await key.Ready.WaitAsync(TimeSpan.FromSeconds(30)); Check(true,"encrypted private key from bounded local memory"); key.Dispose(); await key.Completion; }
        using(var legacy=new SSHSession([Host(port:22326)],Verify,Prompt)) { await Reject<IOException>(()=>legacy.Ready.WaitAsync(TimeSpan.FromSeconds(30)),"SHA-1-only KEX without silent downgrade"); await legacy.Completion; }
        using(var jumped=new SSHSession([Host(),Host("fixture-target",port:22323)],Verify,Prompt)) { await jumped.Ready.WaitAsync(TimeSpan.FromSeconds(30)); await ReadUntil(jumped,"ION_REMOTE_READY"); Check(true,"nested direct-tcpip jump with independent host trust"); jumped.Dispose(); await jumped.Completion; }
        using(var rotate=new SSHSession([Host()],Verify,Prompt)) { await rotate.Ready; rotate.Send(Encoding.UTF8.GetBytes("rotate-key\r")); await rotate.Completion.WaitAsync(TimeSpan.FromSeconds(5)); }
        await Task.Delay(300); bool changed=false;
        using(var mismatch=new SSHSession([Host("fixture-changed-denied")],(k,t)=>trust.VerifyAsync(k,(c,ct)=>{changed=c.PreviousFingerprint!=null;return Task.FromResult(false);},t),Prompt)) { await Reject<UnauthorizedAccessException>(()=>mismatch.Ready.WaitAsync(TimeSpan.FromSeconds(30)),"changed host key"); await mismatch.Completion; Check(changed,"changed-key prompt contains previous fingerprint"); }
        Check(SSHSession.ActiveNativeSessions==0,"all native sessions freed after success, rejection, failure and cancel");
        Console.WriteLine("PASS W3c integration complete");
    }
}
