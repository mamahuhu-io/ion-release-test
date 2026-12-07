using Ion.Platform;
using System.Text;
static class SFTPChecks
{
    static void Check(bool ok,string name) {if(!ok) throw new Exception(name);Console.WriteLine("PASS W4a "+name);}
    static SSHHost Host(string user="fixture")=>new() {Connection=new() {Alias=user,Hostname="127.0.0.1",Port=user=="no-sftp"?22325:22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"};
    static SSHSession Connect(bool jump=false,string user="fixture")=>new(jump?[Host(),Host(user)]:[Host(user)],(k,t)=>Task.FromResult(true),(c,t)=>Task.FromResult<string[]?>(null));
    static async Task Reject<T>(Func<Task> f,string name) where T:Exception {try {await f();} catch(T) {Check(true,"reject "+name);return;}throw new Exception("Accepted "+name);}
    static async Task Terminal(SSHSession session,string expected)
    {
        var text=new StringBuilder();
        using var deadline=new CancellationTokenSource(TimeSpan.FromSeconds(10));
        while(!deadline.IsCancellationRequested)
        {
            while(session.TryRead(out var b)) text.Append(Encoding.UTF8.GetString(b));
            if(text.ToString().Contains(expected)) return;
            await Task.Delay(10,deadline.Token);
        }
        throw new TimeoutException("Missing terminal reply");
    }
    public static async Task PrepareGUI(string path)
    {
        if(Directory.Exists(path)) throw new IOException("Use fresh GUI fixture data.");
        using var vault=new SSHVaultService(new AppPaths(Path.GetFullPath(path)));
        _=await vault.CreateAsync("fixture-w4-gui-password");
        await vault.EditAsync(d=>d.Upsert(Host(),"公开 SFTP 目录测试"));
        Console.WriteLine("PASS W4a public GUI fixture prepared");
    }
    public static async Task Run()
    {
        Check(new SFTPEntry("中文😀",null,null,null).Label.Contains("中文😀") && !SFTPEntry.DisplayName("line\n\u202E").Contains('\n') && SFTPEntry.DisplayName("line\n\u202E").Contains("\\u{202E}"),"Unicode display preserves text and escapes control/bidi characters");
        Check(SFTPPath.Join("/","C:\\literal") == "/C:\\literal" && SFTPPath.Parent("/中文😀/child")=="/中文😀","POSIX paths do not use Windows separators");
        await Reject<InvalidDataException>(()=>{SFTPPath.Join("/home","../escape");return Task.CompletedTask;},"malformed directory entry");
        await Reject<InvalidDataException>(()=>{SFTPPath.Encode("bad\0path");return Task.CompletedTask;},"NUL path");
        using(var session=Connect())
        {
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));await Terminal(session,"SFTP_TERMINAL_READY");
            SFTPDirectory listing;try {listing=await session.ListDirectoryAsync();}catch {Console.WriteLine("Fixture SSH failure: "+session.Status);throw;}
            Check(listing.Path=="/" && listing.Entries.Any(e=>e.Name=="中文😀" && e.IsDirectory),"real SFTP initial directory and Unicode");
            Check(listing.Entries.Single(e=>e.Name=="readme.txt") is {Size:19,ModifiedUnixSeconds:not null,Permissions:not null},"fixed-width size/time/permissions ABI");
            Check(listing.Entries.Any(e=>e.Name=="directory-link" && e.IsSymbolicLink && !e.IsDirectory),"symbolic link type is preserved");
            var nested=await session.ListDirectoryAsync("/中文😀");Check(nested.Entries.Single().Name=="hello.txt","navigate Unicode directory");
            await Reject<IOException>(async()=>await session.ListDirectoryAsync("/denied"),"permission denied");
            await Reject<IOException>(async()=>await session.ListDirectoryAsync("/missing"),"missing directory");
            using(var cancel=new CancellationTokenSource())
            {
                var slow=session.ListDirectoryAsync("/slow",cancel.Token);
                await Task.Delay(150);session.Send(Encoding.UTF8.GetBytes("echo DURING_SFTP\n"));await Terminal(session,"REPLY:echo DURING_SFTP");
                cancel.Cancel();await Reject<OperationCanceledException>(async()=>await slow.WaitAsync(TimeSpan.FromSeconds(5)),"cancel directory read independently");
            }
            Check(session.Running && (await session.ListDirectoryAsync("/")).Entries.Length>0,"same transport usable after cancellation and errors");
            await Reject<InvalidDataException>(async()=>await session.ListDirectoryAsync("/huge"),"directory over 10000 entries");
            Check((await session.ListDirectoryAsync("/")).Entries.Length>0,"directory limit error closes handle and permits next operation");
            var tasks=Enumerable.Range(0,8).Select(_=>session.ListDirectoryAsync("/slow")).ToArray();
            await Reject<InvalidOperationException>(async()=>await session.ListDirectoryAsync("/"),"bounded request queue");
            await Task.WhenAll(tasks).WaitAsync(TimeSpan.FromSeconds(20));
            using(var cancelled=new CancellationTokenSource()) {cancelled.Cancel();await Reject<OperationCanceledException>(async()=>await session.ListDirectoryAsync("/",cancelled.Token),"pre-cancelled request");}
            session.Dispose();await session.Completion;Check(session.PendingSFTPOperations==0,"session cancellation drains all requests");
        }
        using(var jumped=Connect(jump:true)) {await jumped.Ready.WaitAsync(TimeSpan.FromSeconds(30));Check((await jumped.ListDirectoryAsync("/中文😀")).Entries.Length==1,"SFTP through managed jump");jumped.Dispose();await jumped.Completion;}
        using(var disabled=Connect(user:"no-sftp"))
        {
            await disabled.Ready.WaitAsync(TimeSpan.FromSeconds(30));await Reject<IOException>(async()=>await disabled.ListDirectoryAsync(),"server without SFTP");
            disabled.Send(Encoding.UTF8.GetBytes("echo STILL_CONNECTED\n"));await Terminal(disabled,"REPLY:echo STILL_CONNECTED");disabled.Dispose();await disabled.Completion;
        }
        using(var closing=Connect())
        {
            await closing.Ready.WaitAsync(TimeSpan.FromSeconds(30));var active=closing.ListDirectoryAsync("/slow");var queued=closing.ListDirectoryAsync("/");
            await Task.Delay(100);closing.Dispose();await closing.Completion.WaitAsync(TimeSpan.FromSeconds(5));
            await Reject<IOException>(async()=>await active,"active operation during session close");await Reject<IOException>(async()=>await queued,"queued operation during session close");
        }
        Check(SSHSession.ActiveNativeSFTPSubsystems==0 && SSHSession.ActiveNativeSFTPHandles==0,"all native SFTP subsystem and directory handles freed");
        Check(SSHSession.ActiveNativeSessions==0,"all native SSH sessions freed");
    }
}
