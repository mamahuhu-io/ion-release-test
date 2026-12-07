using System.IO.Pipes;

namespace Ion.Platform.SSHBridge;

/// <summary>One terminal's broker. Call Dispose on pane close, await Completion
/// during host shutdown. Never reads terminal output except its owned SSHSession.</summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class SSHBridgeRegistration : IDisposable,IAsyncDisposable
{
    readonly RemoteFileContext context;
    readonly string helper;
    readonly Func<nint,bool> inPane;
    readonly Func<SSHBridgeTarget,CancellationToken,Task<SSHSession>> connect;
    readonly CancellationTokenSource stop=new();
    readonly HashSet<Guid> used=[];
    public SSHBridgeEndpoint Endpoint {get;}
    public Task Completion {get;}
    // Stable failure category only; never expose credentials/exception messages.
    public string? LastFailure {get;private set;}
    int disposed;
    public SSHBridgeRegistration(RemoteFileContext context,string helper,Func<nint,bool> peerInPane,
        Func<SSHBridgeTarget,CancellationToken,Task<SSHSession>> connect)
    {
        this.context=context;this.helper=Path.GetFullPath(helper);inPane=peerInPane;this.connect=connect;
        if(!Path.IsPathFullyQualified(helper)||!File.Exists(helper)||helper.StartsWith(@"\\",StringComparison.Ordinal))throw new ArgumentException("Local installed helper required.");
        Endpoint=new("ion-ssh-v1-"+Guid.NewGuid().ToString("N"),context.PaneId,BridgeWire.Capability(),Environment.ProcessId);
        // Bind synchronously: fail before exporting a capability if unavailable.
        var first=BridgeSecurity.Server(Endpoint.Pipe);
        Completion=Run(first);
    }
    async Task Run(NamedPipeServerStream first)
    {
        NamedPipeServerStream? listener=first;
        try
        {
            while(!stop.IsCancellationRequested)
            {
                using(var control=listener??BridgeSecurity.Server(Endpoint.Pipe))
                {
                    listener=null;
                    await control.WaitForConnectionAsync(stop.Token).ConfigureAwait(false);
                    try{await Invocation(control).ConfigureAwait(false);LastFailure=null;}
                    catch(OperationCanceledException)when(stop.IsCancellationRequested){break;}
                    catch(Exception ex)when(ex is IOException or InvalidDataException or InvalidOperationException or OperationCanceledException or System.Text.Json.JsonException or System.ComponentModel.Win32Exception)
                    {LastFailure=ex is OperationCanceledException?"Cancelled":"RejectedOrDisconnected";}
                }
                await Task.Delay(20,stop.Token).ConfigureAwait(false);
            }
        }
        catch(OperationCanceledException)when(stop.IsCancellationRequested){}
        finally{listener?.Dispose();}
    }
    async Task Invocation(NamedPipeServerStream control)
    {
        using var handshake=CancellationTokenSource.CreateLinkedTokenSource(stop.Token);
        handshake.CancelAfter(TimeSpan.FromSeconds(10));
        using var peer=BridgeSecurity.Peer(control,helper,inPane);
        var wire=new BridgeWire(control);var hello=await wire.Read(handshake.Token).ConfigureAwait(false);
        if(hello.Kind!="hello" || hello.PaneId!=context.PaneId || hello.InvocationId==Guid.Empty || !BridgeWire.Match(hello.Capability,Endpoint.Capability) || hello.Target==null)
            throw new InvalidDataException("Rejected SSH bridge invocation.");
        hello.Target.Validate();BridgeWire.Size(hello.Cols,hello.Rows);
        if(used.Count>=4096 || !used.Add(hello.InvocationId))throw new InvalidDataException("Repeated or exhausted SSH bridge invocation.");
        using var lease=context.Reserve(hello.InvocationId,hello.Target);
        using var active=CancellationTokenSource.CreateLinkedTokenSource(stop.Token,lease.Token);
        string inputName="ion-ssh-in-"+Guid.NewGuid().ToString("N"),outputName="ion-ssh-out-"+Guid.NewGuid().ToString("N"),capability=BridgeWire.Capability();
        using var input=BridgeSecurity.Server(inputName);using var output=BridgeSecurity.Server(outputName);
        await wire.Send(new("offer"){InvocationId=hello.InvocationId,InputPipe=inputName,OutputPipe=outputName,Capability=capability},handshake.Token).ConfigureAwait(false);
        async Task Attach(NamedPipeServerStream pipe)
        {
            await pipe.WaitForConnectionAsync(handshake.Token).ConfigureAwait(false);BridgeSecurity.SamePeer(pipe,peer);
            var attach=await new BridgeWire(pipe).Read(handshake.Token).ConfigureAwait(false);
            if(attach.Kind!="attach" || attach.InvocationId!=hello.InvocationId || !BridgeWire.Match(attach.Capability,capability))throw new InvalidDataException("Rejected SSH bridge channel.");
        }
        await Task.WhenAll(Attach(input),Attach(output)).ConfigureAwait(false);
        handshake.CancelAfter(Timeout.InfiniteTimeSpan);
        SSHSession? session=null;Task? receive=null,send=null;
        int exiting=0;
        var restored=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        // Control keeps running during authentication and congested data writes.
        Task commands=Task.Run(async()=>
        {
            try
            {
                while(true)
                {
                    var message=await wire.Read(active.Token).ConfigureAwait(false);
                    if(message.InvocationId!=hello.InvocationId)throw new InvalidDataException("Invocation mismatch.");
                    if(message.Kind=="closed" && Volatile.Read(ref exiting)==1 && message.Restored){restored.TrySetResult();return;}
                    if(message.Kind=="cancel"){active.Cancel();return;}
                    if(message.Kind!="resize")throw new InvalidDataException("Unexpected SSH bridge control.");
                    BridgeWire.Size(message.Cols,message.Rows);Volatile.Read(ref session)?.Resize(message.Cols,message.Rows);
                }
            }
            finally{if(!restored.Task.IsCompletedSuccessfully)active.Cancel();}
        });
        Task peerExit=Task.Run(async()=>
        {
            try{while(!peer.Exited)await Task.Delay(100,active.Token).ConfigureAwait(false);}
            finally{if(Volatile.Read(ref exiting)==0)active.Cancel();}
        });
        try
        {
            // The connector must honour cancellation and return exclusive ownership.
            // It uses existing vault/host-key UI in P2, never helper-supplied secrets.
            session=await connect(hello.Target,active.Token).ConfigureAwait(false);
            session.Resize(hello.Cols,hello.Rows);
            await session.Ready.WaitAsync(active.Token).ConfigureAwait(false);
            if(!context.Attach(lease,session))throw new OperationCanceledException(active.Token);
            await wire.Send(new("ready"){InvocationId=hello.InvocationId,Source=context.Current?.Target.Source,Language=UILanguage.Current},active.Token).ConfigureAwait(false);
            receive=Task.Run(async()=>
            {
                byte[] buffer=new byte[16384];
                try
                {
                    while(true)
                    {
                        int length=await input.ReadAsync(buffer,active.Token).ConfigureAwait(false);
                        if(length==0)throw new EndOfStreamException();
                        while(!session.Send(buffer.AsSpan(0,length)))
                        {if(!session.Running)return;await Task.Delay(5,active.Token).ConfigureAwait(false);}
                    }
                }
                finally{if(Volatile.Read(ref exiting)==0)active.Cancel();}
            });
            send=Task.Run(async()=>
            {
                while(true)
                {
                    while(session.TryRead(out byte[] bytes))
                    {
                        using var deadline=CancellationTokenSource.CreateLinkedTokenSource(active.Token);
                        deadline.CancelAfter(TimeSpan.FromSeconds(10));
                        await output.WriteAsync(BitConverter.GetBytes(bytes.Length),deadline.Token).ConfigureAwait(false);
                        await output.WriteAsync(bytes,deadline.Token).ConfigureAwait(false);
                    }
                    if(!session.Running)break;
                    await Task.Delay(5,active.Token).ConfigureAwait(false);
                }
                await session.Completion.ConfigureAwait(false);
                // An explicit EOF frame preserves buffered tail bytes; Disconnect
                // can discard unread pipe data and race the control exit message.
                await output.WriteAsync(new byte[4],active.Token).ConfigureAwait(false);
                Volatile.Write(ref exiting,1);
                await wire.Send(new("exit"){InvocationId=hello.InvocationId,ExitCode=session.ExitCode??255},active.Token).ConfigureAwait(false);
                using var closing=CancellationTokenSource.CreateLinkedTokenSource(active.Token);closing.CancelAfter(TimeSpan.FromSeconds(5));
                await restored.Task.WaitAsync(closing.Token).ConfigureAwait(false);
            });
            await Task.WhenAny(commands,peerExit,receive,send).ConfigureAwait(false);
            // Propagate expected errors through one cleanup boundary.
            if(send.IsCompleted || Volatile.Read(ref exiting)==1)await send.ConfigureAwait(false);
            else active.Token.ThrowIfCancellationRequested();
        }
        finally
        {
            active.Cancel();input.Dispose();output.Dispose();
            // Dispose even if Ready failed or cancellation raced attachment.
            session?.Dispose();lease.Dispose();
            var tasks=new[]{commands,peerExit,receive,send}.OfType<Task>().ToArray();
            try{await Task.WhenAll(tasks).ConfigureAwait(false);}
            catch(Exception ex)when(ex is IOException or OperationCanceledException or ObjectDisposedException or InvalidDataException){}
        }
    }
    public void Dispose(){if(Interlocked.Exchange(ref disposed,1)==0)stop.Cancel();}
    public async ValueTask DisposeAsync(){Dispose();try{await Completion.ConfigureAwait(false);}finally{stop.Dispose();}}
}
