using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Ion.Platform;

public sealed partial class SSHSession
{
    internal Task<SFTPEntry?> InspectPathAsync(string path,CancellationToken token=default)=>MetadataAsync(path,false,token);
    internal async Task CreateRemoteDirectoryAsync(string path,CancellationToken token=default)=>_ = await MetadataAsync(path,true,token).ConfigureAwait(false);
    async Task<SFTPEntry?> MetadataAsync(string path,bool create,CancellationToken token)
    {
        _=SFTPPath.Encode(path);
        if(!path.StartsWith('/') || path.Split('/').Any(p=>p is "." or ".."))throw new InvalidDataException("Expected absolute remote path without dot segments.");
        await Ready.WaitAsync(token).ConfigureAwait(false);
        var request=new MetadataRequest(path,create,token);
        lock(sftpGate)
        {
            if(sftpClosed || !Running || Volatile.Read(ref disposed)!=0)throw new IOException("SSH session closed.");
            if(sftpQueue.Count+(directoryRequest==null?0:1)>=8)throw new InvalidOperationException("SFTP queue is full (8 operations).");
            token.ThrowIfCancellationRequested();sftpQueue.Enqueue(request);
        }
        return await request.Result.Task.ConfigureAwait(false);
    }
    sealed class MetadataRequest(string path,bool create,CancellationToken token) : ISFTPRequest
    {
        internal readonly TaskCompletionSource<SFTPEntry?> Result=new(TaskCreationOptions.RunContinuationsAsynchronously);
        readonly Stopwatch clock=new();
        GCHandle pin;IntPtr subsystem;int state;bool pending,finished;
        Exception? failure;SFTPEntry? entry;
        public bool Done=>state==3;
        void Advance(int next){state=next;pending=false;clock.Restart();}
        public bool Step(IntPtr session)
        {
            if(finished)return false;
            if(!clock.IsRunning)clock.Start();
            if(clock.Elapsed>TimeSpan.FromSeconds(20))throw new TimeoutException("SFTP metadata operation timed out.");
            if(token.IsCancellationRequested && !pending && state<2){failure=new OperationCanceledException(token);Advance(subsystem==IntPtr.Zero?3:2);}
            if(Done){Finish();return true;}
            try
            {
                if(!pin.IsAllocated)pin=GCHandle.Alloc(SFTPPath.Encode(path),GCHandleType.Pinned);
                int rc;
                switch(state)
                {
                    case 0:
                        subsystem=SSHNative.SFTPInit(session);
                        if(subsystem==IntPtr.Zero){rc=SSHNative.Errno(session);if(rc==SSHNative.Again){pending=true;return false;}throw new IOException("Cannot open SFTP metadata subsystem.");}
                        Advance(1);break;
                    case 1:
                        if(create)rc=SSHNative.SFTPMkdir(subsystem,pin.AddrOfPinnedObject(),(uint)SFTPPath.Encode(path).Length);
                        else
                        {
                            rc=SSHNative.SFTPLstat(subsystem,pin.AddrOfPinnedObject(),(uint)SFTPPath.Encode(path).Length,out var a);
                            if(rc==0)entry=new(path.Split('/').Last(),(a.Flags&1)!=0?a.Size:null,(a.Flags&8)!=0?a.Modified:null,(a.Flags&4)!=0?a.Permissions:null);
                        }
                        if(rc==SSHNative.Again){pending=true;return false;}
                        if(rc!=0 && (create || SSHNative.SFTPError(subsystem) is not (2 or 10)))throw new IOException($"SFTP {(create?"mkdir":"lstat")} failed ({rc}, status {SSHNative.SFTPError(subsystem)}).");
                        Advance(2);break;
                    case 2:
                        rc=SSHNative.SFTPShutdown(subsystem);if(rc==SSHNative.Again){pending=true;return false;}
                        subsystem=IntPtr.Zero;if(rc!=0)failure??=new IOException("SFTP metadata shutdown failed.");Advance(3);Finish();break;
                }
            }
            catch(Exception ex){failure=ex;Advance(subsystem==IntPtr.Zero?3:2);if(Done)Finish();}
            return true;
        }
        void Finish(){if(finished)return;finished=true;if(pin.IsAllocated)pin.Free();if(failure is OperationCanceledException)Result.TrySetCanceled(token);else if(failure!=null)Result.TrySetException(failure);else Result.TrySetResult(entry);}
        public void Abort(){try{if(subsystem!=IntPtr.Zero)SSHNative.SFTPShutdown(subsystem);}finally{subsystem=IntPtr.Zero;failure=new IOException("SSH disconnected during metadata operation.");Advance(3);Finish();}}
    }
}
