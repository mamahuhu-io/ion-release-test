using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Threading.Channels;
using System.Text;
using Microsoft.Win32.SafeHandles;

namespace Ion.Platform.SSHBridge;

// Dedicated OS threads, not pool threads: cancellation can never cancel another
// component's synchronous IO after the thread returns to the pool.
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal sealed class BridgeConsole : IAsyncDisposable
{
    readonly nint input=GetStdHandle(-10),output=GetStdHandle(-11);
    readonly uint inputMode,outputMode,inputCP,outputCP;
    readonly CancellationTokenSource stop=new();
    readonly Channel<byte[]> incoming=Channel.CreateBounded<byte[]>(new BoundedChannelOptions(4){SingleWriter=true,SingleReader=true});
    readonly Channel<byte[]> outgoing=Channel.CreateBounded<byte[]>(new BoundedChannelOptions(16){SingleWriter=true,SingleReader=true});
    readonly Worker reader,writer;
    public ChannelReader<byte[]> Input=>incoming.Reader;
    public bool Restored {get;private set;}
    public BridgeConsole()
    {
        if(!GetConsoleMode(input,out inputMode)||!GetConsoleMode(output,out outputMode))throw new IOException("An interactive console is required.");
        inputCP=GetConsoleCP();outputCP=GetConsoleOutputCP();
        if(!SetConsoleCP(65001)||!SetConsoleOutputCP(65001)||!SetConsoleMode(input,(inputMode&~7u)|0x200)||!SetConsoleMode(output,outputMode|5))
        {Restore();throw new IOException("Cannot configure bridge console.");}
        reader=new(Read);writer=new(Write);
    }
    public static (int Cols,int Rows) Size()
    {
        if(!GetConsoleScreenBufferInfo(GetStdHandle(-11),out var info))throw new IOException("Console size unavailable.");
        return(info.Right-info.Left+1,info.Bottom-info.Top+1);
    }
    void Read()
    {
        try
        {
            char[] chars=new char[4096];byte[] bytes=new byte[16384];var encoder=new UTF8Encoding(false,true).GetEncoder();
            while(!stop.IsCancellationRequested)
            {
                if(!ReadConsoleW(input,chars,(uint)chars.Length,out uint count,0))
                {if(stop.IsCancellationRequested)return;throw new Win32Exception();}
                if(count==0){if(stop.IsCancellationRequested)return;continue;}
                int length=encoder.GetBytes(chars,0,(int)count,bytes,0,false);
                if(length>0)incoming.Writer.WriteAsync(bytes.AsSpan(0,length).ToArray(),stop.Token).AsTask().GetAwaiter().GetResult();
            }
        }
        finally{incoming.Writer.TryComplete();}
    }
    void Write()
    {
        var decoder=new UTF8Encoding(false,false).GetDecoder();char[] chars=new char[32768];
        while(outgoing.Reader.WaitToReadAsync(stop.Token).AsTask().GetAwaiter().GetResult())
        {
            while(outgoing.Reader.TryRead(out var bytes))
            {
                int count=decoder.GetChars(bytes,0,bytes.Length,chars,0,false),offset=0;
                while(offset<count)
                {
                    stop.Token.ThrowIfCancellationRequested();
                    unsafe
                    {
                        fixed(char* p=chars)
                            if(!WriteConsoleW(output,(nint)(p+offset),(uint)(count-offset),out uint written,0)||written==0)throw new IOException("Console write failed.");
                            else offset+=(int)written;
                    }
                }
            }
        }
    }
    public ValueTask Output(byte[] bytes,CancellationToken token)=>outgoing.Writer.WriteAsync(bytes,token);
    public async Task DrainOutput(CancellationToken token)
    {
        outgoing.Writer.TryComplete();await writer.Done.WaitAsync(token).ConfigureAwait(false);
    }
    void Restore()
    {
        Restored=SetConsoleMode(input,inputMode)&SetConsoleMode(output,outputMode)&SetConsoleCP(inputCP)&SetConsoleOutputCP(outputCP);
        Restored&=GetConsoleMode(input,out uint a)&&GetConsoleMode(output,out uint b)&&a==inputMode&&b==outputMode&&GetConsoleCP()==inputCP&&GetConsoleOutputCP()==outputCP;
    }
    public async ValueTask DisposeAsync()
    {
        stop.Cancel();outgoing.Writer.TryComplete();
        bool stopped=await reader.Stop().ConfigureAwait(false)&await writer.Stop().ConfigureAwait(false);
        Restore();stop.Dispose();
        // Never return control to PowerShell with a surviving input consumer.
        if(!stopped)Environment.Exit(125);
    }
    sealed class Worker
    {
        readonly TaskCompletionSource started=new(TaskCreationOptions.RunContinuationsAsynchronously),done=new(TaskCreationOptions.RunContinuationsAsynchronously);
        readonly Thread thread;
        SafeFileHandle? handle;
        public Task Done=>done.Task;
        public Worker(Action action)
        {
            thread=new(()=>
            {
                try
                {
                    handle=OpenThread(1,false,GetCurrentThreadId());
                    if(handle.IsInvalid)throw new Win32Exception();
                    started.TrySetResult();action();done.TrySetResult();
                }
                catch(OperationCanceledException){done.TrySetResult();}
                catch(Exception ex){started.TrySetException(ex);done.TrySetException(ex);}
            }){IsBackground=true,Name="Ion SSH console IO"};
            thread.Start();
        }
        public async Task<bool> Stop()
        {
            try{await started.Task.ConfigureAwait(false);}catch{}
            var clock=System.Diagnostics.Stopwatch.StartNew();
            while(thread.IsAlive && clock.Elapsed<TimeSpan.FromSeconds(4))
            {
                if(handle is {IsInvalid:false})CancelSynchronousIo(handle);
                await Task.Delay(15).ConfigureAwait(false);
            }
            bool stopped=!thread.IsAlive;
            if(stopped)handle?.Dispose();
            // Observe failures even during disconnect teardown.
            try{await done.Task.WaitAsync(TimeSpan.FromMilliseconds(50)).ConfigureAwait(false);}catch{}
            return stopped;
        }
    }
    [StructLayout(LayoutKind.Sequential)] struct BufferInfo{public short X,Y,CursorX,CursorY;public ushort Attributes;public short Left,Top,Right,Bottom,MaxX,MaxY;}
    [DllImport("kernel32.dll")] static extern nint GetStdHandle(int id);
    [DllImport("kernel32.dll")] static extern bool GetConsoleMode(nint h,out uint mode);
    [DllImport("kernel32.dll")] static extern bool SetConsoleMode(nint h,uint mode);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool ReadConsoleW(nint h,[Out] char[] chars,uint count,out uint read,nint control);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern bool WriteConsoleW(nint h,nint chars,uint count,out uint written,nint reserved);
    [DllImport("kernel32.dll")] static extern bool GetConsoleScreenBufferInfo(nint h,out BufferInfo info);
    [DllImport("kernel32.dll")] static extern uint GetConsoleCP();
    [DllImport("kernel32.dll")] static extern uint GetConsoleOutputCP();
    [DllImport("kernel32.dll")] static extern bool SetConsoleCP(uint cp);
    [DllImport("kernel32.dll")] static extern bool SetConsoleOutputCP(uint cp);
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("kernel32.dll",SetLastError=true)] static extern SafeFileHandle OpenThread(uint access,bool inherit,uint id);
    [DllImport("kernel32.dll")] static extern bool CancelSynchronousIo(SafeFileHandle thread);
}
