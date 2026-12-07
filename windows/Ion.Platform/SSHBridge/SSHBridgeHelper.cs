using System.IO.Pipes;

namespace Ion.Platform.SSHBridge;

[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public static class SSHBridgeHelper
{
    public static async Task<int> Run(SSHBridgeEndpoint endpoint,SSHBridgeTarget target,CancellationToken token=default)
    {
        target.Validate();Guid invocation=Guid.NewGuid();
        using var stop=CancellationTokenSource.CreateLinkedTokenSource(token);
        using var control=new NamedPipeClientStream(".",endpoint.Pipe,PipeDirection.InOut,PipeOptions.Asynchronous);
        await control.ConnectAsync(5000,stop.Token).ConfigureAwait(false);BridgeSecurity.VerifyServer(control,endpoint.HostProcessId);
        var wire=new BridgeWire(control);var size=BridgeConsole.Size();
        using var deadline=CancellationTokenSource.CreateLinkedTokenSource(stop.Token);deadline.CancelAfter(TimeSpan.FromSeconds(10));
        await wire.Send(new("hello"){PaneId=endpoint.PaneId,InvocationId=invocation,Capability=endpoint.Capability,Target=target,Cols=size.Cols,Rows=size.Rows},deadline.Token).ConfigureAwait(false);
        var offer=await wire.Read(deadline.Token).ConfigureAwait(false);
        if(offer.Kind!="offer" || offer.InvocationId!=invocation || offer.InputPipe==null || offer.OutputPipe==null || offer.Capability?.Length!=64 || !offer.InputPipe.StartsWith("ion-ssh-in-",StringComparison.Ordinal)||!offer.OutputPipe.StartsWith("ion-ssh-out-",StringComparison.Ordinal))throw new InvalidDataException("Invalid SSH bridge offer.");
        using var input=new NamedPipeClientStream(".",offer.InputPipe,PipeDirection.InOut,PipeOptions.Asynchronous);
        using var output=new NamedPipeClientStream(".",offer.OutputPipe,PipeDirection.InOut,PipeOptions.Asynchronous);
        async Task Attach(NamedPipeClientStream pipe)
        {
            await pipe.ConnectAsync(5000,deadline.Token).ConfigureAwait(false);BridgeSecurity.VerifyServer(pipe,endpoint.HostProcessId);
            await new BridgeWire(pipe).Send(new("attach"){InvocationId=invocation,Capability=offer.Capability},deadline.Token).ConfigureAwait(false);
        }
        await Task.WhenAll(Attach(input),Attach(output)).ConfigureAwait(false);
        deadline.CancelAfter(Timeout.InfiniteTimeSpan);
        var ready=await wire.Read(stop.Token).ConfigureAwait(false);
        if(ready.Kind!="ready"||ready.InvocationId!=invocation)throw new InvalidDataException("SSH bridge not ready.");
        if (ready.Source is "vault" or "openssh")
        {
            string source = ready.Source == "vault"
                ? UILanguage.Legacy("来源：保险库主机", "Source: saved vault host", ready.Language)
                : UILanguage.Legacy("来源：OpenSSH 配置", "Source: OpenSSH configuration", ready.Language);
            Console.Error.WriteLine("[Ion] " + source);
        }
        var console=new BridgeConsole();int exit=255;
        Task? send=null,receive=null,resize=null;Task<BridgeMessage>? exitTask=null;
        try
        {
            send=Task.Run(async()=>
            {
                try{await foreach(var data in console.Input.ReadAllAsync(stop.Token))await input.WriteAsync(data,stop.Token).ConfigureAwait(false);}
                finally{stop.Cancel();}
            });
            receive=Task.Run(async()=>
            {
                byte[] header=new byte[4];
                while(true)
                {
                    await output.ReadExactlyAsync(header,stop.Token).ConfigureAwait(false);
                    int count=System.Buffers.Binary.BinaryPrimitives.ReadInt32LittleEndian(header);
                    if(count==0)break;
                    if(count is <0 or >65536)throw new InvalidDataException("Invalid SSH bridge output length.");
                    byte[] bytes=new byte[count];await output.ReadExactlyAsync(bytes,stop.Token).ConfigureAwait(false);
                    // The decoder can receive arbitrary UTF-8 boundaries.
                    for(int offset=0;offset<count;offset+=16384)await console.Output(bytes.AsSpan(offset,Math.Min(16384,count-offset)).ToArray(),stop.Token).ConfigureAwait(false);
                }
                await console.DrainOutput(stop.Token).ConfigureAwait(false);
            });
            resize=Task.Run(async()=>
            {
                while(true)
                {
                    await Task.Delay(60,stop.Token).ConfigureAwait(false);var current=BridgeConsole.Size();
                    if(current!=size){await wire.Send(new("resize"){InvocationId=invocation,Cols=current.Cols,Rows=current.Rows},stop.Token).ConfigureAwait(false);size=current;}
                }
            });
            exitTask=wire.Read(stop.Token);
            var first=await Task.WhenAny(exitTask,send,receive,resize).ConfigureAwait(false);
            if(first==receive && receive.IsCompletedSuccessfully)first=await Task.WhenAny(exitTask,send,resize).ConfigureAwait(false);
            if(first!=exitTask){await first.ConfigureAwait(false);throw new IOException("SSH bridge data channel ended.");}
            var ended=await exitTask.ConfigureAwait(false);
            if(ended.Kind!="exit"||ended.InvocationId!=invocation)throw new InvalidDataException("Invalid SSH bridge completion.");
            await receive.ConfigureAwait(false);exit=ended.ExitCode;
        }
        catch(Exception ex)when(ex is IOException or OperationCanceledException or ObjectDisposedException){exit=255;}
        finally
        {
            stop.Cancel();await console.DisposeAsync().ConfigureAwait(false);
            try{await Task.WhenAll(new Task?[]{send,receive,resize,exitTask}.OfType<Task>()).ConfigureAwait(false);}catch(Exception ex)when(ex is IOException or OperationCanceledException or ObjectDisposedException){}
            try
            {
                using var close=new CancellationTokenSource(TimeSpan.FromSeconds(2));
                await wire.Send(new("closed"){InvocationId=invocation,Restored=console.Restored},close.Token).ConfigureAwait(false);
            }
            catch(Exception ex)when(ex is IOException or OperationCanceledException){}
        }
        return exit;
    }
}
