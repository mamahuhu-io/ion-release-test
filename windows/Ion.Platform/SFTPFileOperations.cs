using System.Diagnostics;
using System.Runtime.InteropServices;
namespace Ion.Platform;

public sealed partial class SSHSession
{
    public async Task MakeDirectoryAsync(string directory,string name,CancellationToken token=default)
    {
        string path=SFTPPath.Join(directory,name);ValidateRemoteTransferPath(path);await CheckRemoteParents(path,token).ConfigureAwait(false);
        if(await InspectPathAsync(path,token).ConfigureAwait(false)!=null)throw new IOException("A file or directory already uses this name.");
        await CreateRemoteDirectoryAsync(path,token).ConfigureAwait(false);
    }
    public Task RenameEntryAsync(string directory,SFTPEntry entry,string name,CancellationToken token=default)=>MutateEntry(directory,entry,SFTPPath.Join(directory,name),false,token);
    public Task DeleteEntryAsync(string directory,SFTPEntry entry,CancellationToken token=default)=>MutateEntry(directory,entry,null,true,token);
    async Task MutateEntry(string directory,SFTPEntry entry,string? destination,bool delete,CancellationToken token)
    {
        string path=SFTPPath.Join(directory,entry.Name);ValidateRemoteTransferPath(path);if(destination!=null){ValidateRemoteTransferPath(destination);if(destination==path)throw new InvalidDataException("Choose a different name.");}
        if(entry.IsSymbolicLink||entry.Permissions is not {} permissions||(permissions&0xf000) is not (0x8000 or 0x4000))throw new InvalidDataException("Only regular files and explicit directories can be managed; links are not followed.");
        await Ready.WaitAsync(token).ConfigureAwait(false);await CheckRemoteParents(path,token).ConfigureAwait(false);var request=new MutationRequest(path,destination,entry,delete,token);
        lock(sftpGate){if(sftpClosed||!Running||Volatile.Read(ref disposed)!=0)throw new IOException("SSH session closed.");if(sftpQueue.Count+(directoryRequest==null?0:1)>=8)throw new InvalidOperationException("SFTP queue full.");token.ThrowIfCancellationRequested();sftpQueue.Enqueue(request);}
        await request.Result.Task.ConfigureAwait(false);
    }
    sealed class MutationRequest(string path,string? destination,SFTPEntry expected,bool delete,CancellationToken token):ISFTPRequest
    {
        internal readonly TaskCompletionSource Result=new(TaskCreationOptions.RunContinuationsAsynchronously);
        readonly List<GCHandle> pins=[];readonly Stopwatch clock=Stopwatch.StartNew();IntPtr subsystem,pointer,target;uint size,targetSize;int state;bool pending,finished,attempted,applied;Exception? failure;
        public bool Done=>state==5;
        IntPtr Pin(string text,out uint length){var bytes=SFTPPath.Encode(text);length=(uint)bytes.Length;var pin=GCHandle.Alloc(bytes,GCHandleType.Pinned);pins.Add(pin);return pin.AddrOfPinnedObject();}
        void Advance(int next){state=next;pending=false;clock.Restart();}
        bool Again(int rc){pending=rc==SSHNative.Again;return pending;}
        public bool Step(IntPtr session)
        {
            if(finished)return false;if(clock.Elapsed>TimeSpan.FromSeconds(20))throw new TimeoutException("File operation timed out; verify the target before retrying.");
            if(token.IsCancellationRequested&&!pending&&!attempted&&state<4){failure=new OperationCanceledException(token);Advance(subsystem==IntPtr.Zero?5:4);}
            if(Done){Finish();return true;}
            try
            {
                int rc;
                switch(state)
                {
                    case 0:if(pointer==IntPtr.Zero){pointer=Pin(path,out size);if(destination!=null)target=Pin(destination,out targetSize);}subsystem=SSHNative.SFTPInit(session);if(subsystem==IntPtr.Zero){rc=SSHNative.Errno(session);if(Again(rc))return false;throw new IOException("Cannot open file operation subsystem.");}Advance(1);break;
                    case 1:rc=SSHNative.SFTPLstat(subsystem,pointer,size,out var attrs);if(Again(rc))return false;
                        if(rc!=0||(attrs.Flags&4)==0||attrs.Permissions!=expected.Permissions||expected.Size is {} n&&((attrs.Flags&1)==0||attrs.Size!=n)||expected.ModifiedUnixSeconds is {} time&&((attrs.Flags&8)==0||attrs.Modified!=time))throw new IOException("Selected entry changed; refresh and select it again.");Advance(destination==null?3:2);break;
                    case 2:rc=SSHNative.SFTPLstat(subsystem,target,targetSize,out _);if(Again(rc))return false;if(rc==0||SSHNative.SFTPError(subsystem) is not (2 or 10))throw new IOException("Rename destination exists or cannot be inspected; no overwrite performed.");Advance(3);break;
                    case 3:attempted=true;rc=delete?(expected.IsDirectory?SSHNative.SFTPRemoveDirectory(subsystem,pointer,size):SSHNative.SFTPUnlink(subsystem,pointer,size)):SSHNative.SFTPCommit(subsystem,pointer,size,target,targetSize);if(Again(rc))return false;
                        if(rc!=0)throw new IOException($"File operation failed (status {SSHNative.SFTPError(subsystem)}). Directories must be empty; rename never overwrites.");applied=true;Advance(4);break;
                    case 4:rc=SSHNative.SFTPShutdown(subsystem);if(Again(rc))return false;subsystem=IntPtr.Zero;Advance(5);Finish();break;
                }
            }
            catch(Exception ex){failure=ex;Advance(subsystem==IntPtr.Zero?5:4);if(Done)Finish();}
            return true;
        }
        void Finish(){if(finished)return;finished=true;foreach(var pin in pins)if(pin.IsAllocated)pin.Free();pins.Clear();if(applied)Result.TrySetResult();else if(failure is OperationCanceledException)Result.TrySetCanceled(token);else Result.TrySetException(failure??new IOException("File operation did not complete."));}
        public void Abort(){try{if(subsystem!=IntPtr.Zero)SSHNative.SFTPShutdown(subsystem);}finally{subsystem=IntPtr.Zero;failure=new IOException(attempted?"SSH disconnected during file operation; outcome unknown, refresh before retrying.":"SSH disconnected before file operation.");Advance(5);Finish();}}
    }
}
