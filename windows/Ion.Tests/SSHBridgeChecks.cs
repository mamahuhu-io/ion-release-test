using System.Diagnostics;
using System.IO.Pipes;
using System.Buffers.Binary;
using System.Text;
using System.Text.Json;
using Ion.NativeBridge;
using Ion.Platform;
using Ion.Platform.SSHBridge;

static class SSHBridgeChecks
{
    static int checks,connections,port;
    static string pin="",root="",helper=Path.Combine(AppContext.BaseDirectory,"ion-ssh.exe");
    static readonly List<string> passed=[];
    static readonly object resultGate=new();
    static void Check(bool value,string message)
    {lock(resultGate){if(!value)throw new Exception("FAIL P1 "+message);checks++;passed.Add(message);Console.WriteLine("PASS P1 "+message);}}
    static async Task Until(Func<bool> predicate,string what,int seconds=10)
    {
        var clock=Stopwatch.StartNew();
        while(clock.Elapsed<TimeSpan.FromSeconds(seconds)){if(predicate())return;await Task.Delay(25);}
        throw new TimeoutException(what);
    }
    static Task<SSHSession> Connect(SSHBridgeTarget target,CancellationToken token)
    {
        Check(target==new SSHBridgeTarget("vault","fixture"),"connector receives explicit vault source");
        Interlocked.Increment(ref connections);
        return Task.FromResult(new SSHSession([new(){Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=port,User="fixture"},Authentication="password",Password="PUBLIC-BRIDGE-FIXTURE"}],
            (key,_)=>Task.FromResult(key.Fingerprint==pin),(_,_)=>throw new Exception("Unexpected extra credential prompt"),token));
    }
    public static async Task Run(int fixturePort,string fingerprint,string resultDirectory)
    {
        port=fixturePort;pin=fingerprint;root=Path.GetFullPath(resultDirectory);
        if(Directory.Exists(root))throw new IOException("Result directory must be new.");Directory.CreateDirectory(root);
        try
        {
            Check(File.Exists(helper),"formal helper is deployed beside host");
            using(var child=Process.Start(new ProcessStartInfo(helper,"--ion-vault fixture"){UseShellExecute=false,RedirectStandardError=true})!)
            {await child.WaitForExitAsync();Check(child.ExitCode==125,"helper refuses absent registered context");}
            await Protocol();
            await TwoPanes();
            await Broken("broker");await Broken("helper");await Broken("pane");
            await ConnectingCancellation();
            await Backpressure();
            await Until(()=>SSHSession.ActiveNativeSessions==0,"native session teardown");
            Check(SSHSession.ActiveNativeSFTPHandles==0 && SSHSession.ActiveNativeSFTPSubsystems==0,"native SFTP resources return to zero");
            Check(true,"native SSH resources return to zero");
            Console.WriteLine($"PASS P1 {checks} checks / {System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture} / {connections} fixture connections");
        }
        finally{File.WriteAllText(Path.Combine(root,"result.json"),JsonSerializer.Serialize(new{checks,connections,passed},new JsonSerializerOptions{WriteIndented=true}));}
    }
    static async Task Protocol()
    {
        using var context=new RemoteFileContext();
        int calls=0;
        await using var broker=new SSHBridgeRegistration(context,Environment.ProcessPath!,_=>true,(_,_)=>{calls++;throw new IOException("Must not connect.");});
        var e=broker.Endpoint;
        Check(!e.ToString().Contains(e.Capability,StringComparison.Ordinal),"diagnostic formatting redacts capability");
        async Task Bad(string kind)
        {
            using var client=new NamedPipeClientStream(".",e.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous);
            await client.ConnectAsync(5000);
            var message=new BridgeMessage("hello"){PaneId=e.PaneId,InvocationId=Guid.NewGuid(),Capability=e.Capability,Target=new("vault","fixture"),Cols=80,Rows=24};
            if(kind=="capability")message=message with{Capability=new string('0',64)};
            if(kind=="pane")message=message with{PaneId=Guid.NewGuid()};
            if(kind=="version")message=message with{Version=99};
            if(kind=="source")message=message with{Target=new("external","fixture")};
            if(kind=="external-arguments")message=message with{Target=new("openssh","fixture")};
            if(kind=="vault-arguments")message=message with{Target=new("vault","fixture"){Arguments=["fixture"]}};
            if(kind=="dimensions")message=message with{Rows=0};
            if(kind=="oversize")
            {byte[] bytes=new byte[4];BinaryPrimitives.WriteInt32LittleEndian(bytes,8193);await client.WriteAsync(bytes);}
            else await new BridgeWire(client).Send(message,CancellationToken.None);
            bool rejected=false;
            try{byte[] b=new byte[1];rejected=await client.ReadAsync(b).AsTask().WaitAsync(TimeSpan.FromSeconds(3))==0;}catch(IOException){rejected=true;}
            Check(rejected && calls==0 && context.Current==null,"reject "+kind+" before authentication");
        }
        foreach(string kind in new[]{"capability","pane","version","source","external-arguments","vault-arguments","dimensions","oversize"})await Bad(kind);
        // A consumed invocation cannot be reused, even after its channel setup fails.
        Guid replay=Guid.NewGuid();
        for(int attempt=0;attempt<2;attempt++)
        {
            using var client=new NamedPipeClientStream(".",e.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous);await client.ConnectAsync(5000);
            var wire=new BridgeWire(client);await wire.Send(new("hello"){PaneId=e.PaneId,InvocationId=replay,Capability=e.Capability,Target=new("vault","fixture"),Cols=80,Rows=24},CancellationToken.None);
            if(attempt==0)
            {
                var offer=await wire.Read(CancellationToken.None);Check(offer.Kind=="offer","authenticated invocation receives isolated channel offer");
                // Wake both pending channel accepts; close without Attach frames.
                using var a=new NamedPipeClientStream(".",offer.InputPipe!,PipeDirection.InOut,PipeOptions.Asynchronous);
                using var b=new NamedPipeClientStream(".",offer.OutputPipe!,PipeDirection.InOut,PipeOptions.Asynchronous);
                await Task.WhenAll(a.ConnectAsync(3000),b.ConnectAsync(3000));
            }
            else
            {
                bool rejected=false;try{await wire.Read(CancellationToken.None);}catch(IOException){rejected=true;}
                Check(rejected && calls==0,"consumed invocation ID cannot replay");
            }
        }
        // Real OS peer checking, independent of nonce validation.
        await using var wrongImage=new SSHBridgeRegistration(new RemoteFileContext(),helper,_=>true,(_,_)=>throw new Exception());
        using(var client=new NamedPipeClientStream(".",wrongImage.Endpoint.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous))
        {await client.ConnectAsync(3000);byte[] bytes=new byte[1];Check(await client.ReadAsync(bytes)==0,"different executable rejected by pipe peer identity");}
        await using var wrongJob=new SSHBridgeRegistration(new RemoteFileContext(),Environment.ProcessPath!,_=>false,(_,_)=>throw new Exception());
        using(var client=new NamedPipeClientStream(".",wrongJob.Endpoint.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous))
        {await client.ConnectAsync(3000);byte[] bytes=new byte[1];Check(await client.ReadAsync(bytes)==0,"correct executable outside pane job is rejected");}
    }
    sealed class Pane : IAsyncDisposable
    {
        public readonly Terminal Terminal=new(110,32);
        public readonly RemoteFileContext Context=new();
        public readonly SSHBridgeRegistration Broker;
        readonly string name;
        public Pane(string name,Func<SSHBridgeTarget,CancellationToken,Task<SSHSession>>? connect=null)
        {
            this.name=name;Broker=new(Context,helper,Terminal.ContainsProcess,connect??Connect);
            Terminal.Start(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System),"WindowsPowerShell","v1.0","powershell.exe"),["-NoLogo","-NoProfile","-NoExit"],root,Broker.Endpoint.EnvironmentVariables());
        }
        public string Text()
        {
            Terminal.Poll();var frame=Terminal.ReadFrame();return string.Join("\n",frame.Cells.GroupBy(c=>c.Y).OrderBy(g=>g.Key).Select(g=>string.Concat(g.OrderBy(c=>c.X).Select(c=>c.Text))));
        }
        public void Command(string text){Terminal.Input(new{kind="key",text});Terminal.Input(new{key="enter"});}
        public async Task Wait(string marker)
        {
            try{await Until(()=>Text().Contains(marker,StringComparison.Ordinal),name+": "+marker,20);}
            finally{File.WriteAllText(Path.Combine(root,name+"-frame.txt"),Text());}
        }
        public async Task Start()
        {
            await Wait("PS ");Command($"& '{helper.Replace("'","''")}' --ion-vault fixture; Write-Host ('LOCAL_' + 'RETURN=' + $LASTEXITCODE)");
            await Until(()=>Context.Current!=null,name+" binding");
            Command("printf 'REMOTE_%s\\n' READY");await Wait("REMOTE_READY");
        }
        public async ValueTask DisposeAsync(){await Broker.DisposeAsync();Context.Dispose();Terminal.Dispose();}
    }
    static async Task TwoPanes()
    {
        await using var a=new Pane("left");await using var b=new Pane("right");
        await Task.WhenAll(a.Start(),b.Start());
        using(var host=Process.GetCurrentProcess())Check(!a.Terminal.ContainsProcess(host.Handle)&&!b.Terminal.ContainsProcess(host.Handle),"native job membership rejects the host process");
        Check(a.Context.Current!.PaneId!=b.Context.Current!.PaneId && a.Context.Current.Session!=b.Context.Current.Session,"two panes have independent bindings and native sessions");
        a.Command("printf 'LEFT_%s\\n' UNIQUE");b.Command("printf 'RIGHT_%s\\n' UNIQUE");
        await Task.WhenAll(a.Wait("LEFT_UNIQUE"),b.Wait("RIGHT_UNIQUE"));
        Check(!a.Text().Contains("RIGHT_UNIQUE") && !b.Text().Contains("LEFT_UNIQUE"),"pane output never crosses bindings");
        a.Command("printf '\\033[32mUTF_%s\\033[0m\\n' '中文😀'");await a.Wait("UTF_中文😀");
        Check(true,"formal helper Unicode and VT output roundtrip");
        a.Command("printf 'SPLIT_'; printf '\\360'; sleep 0.1; printf '\\237'; sleep 0.1; printf '\\230'; sleep 0.1; printf '\\200\\n'");await a.Wait("SPLIT_😀");
        Check(true,"UTF-8 decoder preserves an emoji split across remote writes");
        var session=a.Context.Current!.Session;
        var listing=await session.ListDirectoryAsync("/");var preview=await session.PreviewTextAsync("/hello.txt");
        Check(listing.Entries.Any(e=>e.Name=="hello.txt") && preview.Text.Contains("中文😀"),"bound remote context serves SFTP while shell active");
        string source=Path.Combine(root,"upload.txt"),destination=Path.Combine(root,"download.txt"),journal=Path.Combine(root,"journal"),remote="/p1-"+Guid.NewGuid().ToString("N")+".txt";
        Directory.CreateDirectory(journal);await File.WriteAllTextAsync(source,"PUBLIC P1 中文😀",new UTF8Encoding(false));
        var upload=await session.TransferFileAsync(true,source,remote,journal);var sent=await upload.Result;
        var download=await session.TransferFileAsync(false,destination,remote,journal);var received=await download.Result;
        Check(sent.Phase=="Completed" && received.Phase=="Completed" && File.ReadAllBytes(source).SequenceEqual(File.ReadAllBytes(destination)),"formal bound session SFTP upload/download exact roundtrip");
        Check(SSHSession.ActiveNativeSessions==2,"SFTP adds no SSH connection to two active panes");
        a.Command("printf 'INT_%s\\n' START");await a.Wait("INT_START");a.Command("sleep 30");await Task.Delay(300);
        a.Terminal.Input(new{kind="key",key="key_c",text="c",mods=2});await Task.Delay(300);a.Command("printf 'INT_CODE_%s\\n' \"$?\"");await a.Wait("INT_CODE_130");
        Check(true,"Ctrl+C interrupts remote command and preserves local host");
        a.Terminal.Resize(120,36);await Task.Delay(250);a.Command("printf 'SIZE_'; stty size");await a.Wait("SIZE_36 120");
        Check(true,"separate control pipe forwards terminal resize");
        Guid firstInvocation=a.Context.Current!.InvocationId;
        a.Command("printf 'TAIL_%s\\n' FINAL; exit 7");await a.Wait("LOCAL_RETURN=7");await a.Wait("TAIL_FINAL");await Until(()=>a.Context.Current==null,"left release");
        Check(true,"explicit output EOF preserves bytes immediately before remote exit");
        Check(b.Context.Current?.Session.Running==true,"one pane exits without releasing sibling context");
        a.Command("Write-Host ('LOCAL_' + 'INPUT_OK')");await a.Wait("LOCAL_INPUT_OK");Check(true,"reader joined and local PowerShell input works after restoration");
        await a.Start();Check(a.Context.Current!.InvocationId!=firstInvocation,"same PowerShell can launch another one-shot invocation");
        var replacement=a.Context.Current!.Session;a.Context.Disconnect(session);
        Check(ReferenceEquals(a.Context.Current?.Session,replacement)&&replacement.Running,"stale disconnect cannot close a replacement session");
        a.Command("exit 0");b.Command("exit 0");await Task.WhenAll(a.Wait("LOCAL_RETURN=0"),b.Wait("LOCAL_RETURN=0"));
        await Until(()=>a.Context.Current==null&&b.Context.Current==null,"both panes release");
        Check(a.Broker.LastFailure==null&&b.Broker.LastFailure==null,"normal close acknowledges restored console and joined workers");
    }
    static async Task Broken(string reason)
    {
        await using var pane=new Pane(reason);await pane.Start();
        if(reason=="broker")pane.Broker.Dispose();
        if(reason=="helper")
        {
            using var process=Process.GetProcessesByName("ion-ssh").Single(p=>pane.Terminal.ContainsProcess(p.Handle));process.Kill();await process.WaitForExitAsync();
        }
        if(reason=="pane")pane.Context.Dispose();
        await Until(()=>pane.Context.Current==null,reason+" context cleanup");
        if(reason!="helper")await pane.Wait("LOCAL_RETURN=255");
        pane.Command("Write-Host ('LOCAL_' + 'RECOVERED')");await pane.Wait("LOCAL_RECOVERED");
        Check(true,reason+" loss clears binding and returns usable local PowerShell");
    }
    static async Task ConnectingCancellation()
    {
        var entered=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);bool cancelled=false;
        await using var pane=new Pane("connecting",async(_,token)=>
        {entered.SetResult();try{await Task.Delay(Timeout.Infinite,token);}finally{cancelled=token.IsCancellationRequested;}throw new Exception();});
        await pane.Wait("PS ");pane.Command($"& '{helper}' --ion-vault fixture; Write-Host ('LOCAL_' + 'CANCEL=' + $LASTEXITCODE)");
        await entered.Task.WaitAsync(TimeSpan.FromSeconds(10));pane.Context.Dispose();
        await pane.Wait("LOCAL_CANCEL=125");Check(cancelled&&pane.Context.Current==null,"pane cancellation during authentication cancels connector before session ownership");
    }
    static async Task Backpressure()
    {
        using var context=new RemoteFileContext();
        // Protocol-level fixture client intentionally runs in this test process.
        await using var broker=new SSHBridgeRegistration(context,Environment.ProcessPath!,_=>true,Connect);
        var e=broker.Endpoint;Guid invocation=Guid.NewGuid();
        using var control=new NamedPipeClientStream(".",e.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous);await control.ConnectAsync(3000);var wire=new BridgeWire(control);
        var hello=new BridgeMessage("hello"){PaneId=e.PaneId,InvocationId=invocation,Capability=e.Capability,Target=new("vault","fixture"),Cols=80,Rows=24};
        await wire.Send(hello,CancellationToken.None);var offer=await wire.Read(CancellationToken.None);
        using var input=new NamedPipeClientStream(".",offer.InputPipe!,PipeDirection.InOut,PipeOptions.Asynchronous);
        using var output=new NamedPipeClientStream(".",offer.OutputPipe!,PipeDirection.InOut,PipeOptions.Asynchronous);
        await Task.WhenAll(input.ConnectAsync(3000),output.ConnectAsync(3000));
        foreach(var pipe in new[]{input,output})await new BridgeWire(pipe).Send(new("attach"){InvocationId=invocation,Capability=offer.Capability},CancellationToken.None);
        await wire.Read(CancellationToken.None);
        await input.WriteAsync(Encoding.UTF8.GetBytes("yes X | head -c 2097152\n"));await Task.Delay(300);
        var clock=Stopwatch.StartNew();await wire.Send(new("cancel"){InvocationId=invocation},CancellationToken.None);
        await Until(()=>context.Current==null,"cancel during output backpressure",3);
        Check(clock.Elapsed<TimeSpan.FromSeconds(3),"cancel control bypasses blocked output data pipe");
    }
}
