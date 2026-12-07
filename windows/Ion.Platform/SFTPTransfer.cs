using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Ion.Platform;

public sealed record SFTPTransferProgress(Guid Id,string Phase,long Bytes,long Total,string? TemporaryPath,string? JournalPath,string? Error=null,string? SHA256=null,long ResumedBytes=0);
public sealed class SFTPTransfer
{
    readonly CancellationTokenSource cancellation;
    SFTPTransferProgress progress;
    internal readonly TaskCompletionSource<SFTPTransferProgress> Completion=new(TaskCreationOptions.RunContinuationsAsynchronously);
    public Task<SFTPTransferProgress> Result=>Completion.Task;
    public SFTPTransferProgress Progress=>Volatile.Read(ref progress);
    internal CancellationToken Token=>cancellation.Token;
    public bool Upload {get;}
    public string LocalPath {get;}
    public string RemotePath {get;}
    internal SFTPTransfer(CancellationToken token,bool upload,string localPath,string remotePath) {Upload=upload;LocalPath=localPath;RemotePath=remotePath;cancellation=CancellationTokenSource.CreateLinkedTokenSource(token);progress=new(Guid.NewGuid(),"Queued",0,0,null,null);}
    internal void Update(SFTPTransferProgress value)=>Volatile.Write(ref progress,value);
    internal void End()=>cancellation.Dispose();
    public void Cancel() {try {cancellation.Cancel();}catch(ObjectDisposedException) {}}
}
internal sealed record SFTPRecoveryRecord(int Version,string Identity,bool Upload,string LocalPath,string RemotePath,string Temporary,Guid TemporaryId,long SourceLength,long SourceModified,string SourceSHA256,SFTPTransferProgress Progress);
public sealed partial class SSHSession
{
    sealed class RecoveryLease : IDisposable
    {
        static readonly System.Collections.Concurrent.ConcurrentDictionary<string,byte> active=new(StringComparer.Ordinal);
        readonly string key;
        public RecoveryLease(string key){this.key=key;if(!active.TryAdd(key,0))throw new IOException("This recovery fragment already has an active task.");}
        public void Dispose()=>active.TryRemove(key,out _);
    }
    string TransferIdentity()=>Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new {endpoints=route.Select(h=>new {h.Connection.Hostname,h.Connection.Port,User=h.Connection.User.Length==0?Environment.UserName:h.Connection.User}),keys=peers.Select(p=>p.Fingerprint)}))));
    static void ValidateRemoteTransferPath(string path)
    {
        _=SFTPPath.Encode(path);
        if(!path.StartsWith('/') || path.EndsWith('/') || path.Split('/').Skip(1).Any(p=>p.Length==0 || p is "." or ".."))throw new InvalidDataException("Use an absolute POSIX file/directory path without empty or dot segments.");
    }
    [SupportedOSPlatform("windows")]
    public async Task<SFTPTransfer> RecoverTransferAsync(string recordPath,string journalDirectory,CancellationToken token=default)
    {
        recordPath=SFTPLocalFile.Validate(recordPath);
        if(!string.Equals(Path.GetDirectoryName(recordPath),Path.GetFullPath(journalDirectory),StringComparison.OrdinalIgnoreCase) || !Path.GetFileName(recordPath).StartsWith("sftp-transfer-",StringComparison.Ordinal) || !recordPath.EndsWith(".json",StringComparison.Ordinal))throw new InvalidDataException("Select a transfer record in this app data directory.");
        var held=new SFTPLocalFile(recordPath);RecoveryLease? lease=null;
        try
        {
            held.OpenSource(true);if(held.File!.Length>1024*1024)throw new InvalidDataException("Recovery record exceeds 1 MiB.");
            var record=JsonSerializer.Deserialize<SFTPRecoveryRecord>(held.File,new JsonSerializerOptions {PropertyNameCaseInsensitive=true})??throw new InvalidDataException("Invalid recovery record.");
            if(record.Progress==null || record.SourceSHA256==null || record.Version!=2 || record.TemporaryId==Guid.Empty || record.SourceLength<0 || record.SourceLength>1024L*1024*1024*1024 || record.SourceSHA256.Length!=64 || !record.SourceSHA256.All(Uri.IsHexDigit) || record.Progress.Phase is not ("Transferring" or "Verifying" or "CheckingPartial" or "HashingSource" or "Failed" or "Cancelled" or "Connecting"))throw new InvalidDataException("Record cannot be resumed; uncertain commits must be inspected and legacy records restarted using a new target.");
            if(Path.GetFileName(recordPath)!="sftp-transfer-"+record.Progress.Id.ToString("N")+".json")throw new InvalidDataException("Recovery record filename does not match its task identity.");
            string temporary=record.Upload?SFTPPath.Join(SFTPPath.Parent(record.RemotePath),".ion-transfer-"+record.TemporaryId.ToString("N")+".part"):Path.Combine(Path.GetDirectoryName(record.LocalPath)!,".ion-transfer-"+record.TemporaryId.ToString("N")+".part");
            if(temporary!=record.Temporary)throw new InvalidDataException("Recovery temporary path is not bound to its owner and target directory.");
            ValidateRemoteTransferPath(record.RemotePath);_=SFTPLocalFile.Validate(record.LocalPath);
            await Ready.WaitAsync(token).ConfigureAwait(false);
            lock(sftpGate)
            {
                if(record.Identity!=TransferIdentity())throw new IOException("Recovery endpoint or verified host key changed.");
                if(sftpClosed || !Running || Volatile.Read(ref disposed)!=0)throw new IOException("SSH session closed.");
                if(sftpQueue.Count+(directoryRequest==null?0:1)>=8)throw new InvalidOperationException("SFTP queue full.");
                token.ThrowIfCancellationRequested();lease=new RecoveryLease(record.Identity+"\n"+record.Temporary);var task=new SFTPTransfer(token,record.Upload,record.LocalPath,record.RemotePath);
                sftpQueue.Enqueue(new FileRequest(task,record.Upload,record.LocalPath,record.RemotePath,journalDirectory,record.Identity,record,held,recoveryLease:lease));return task;
            }
        }
        catch{lease?.Dispose();held.Dispose();throw;}
    }
    [SupportedOSPlatform("windows")] public static string ValidateLocalTransferPath(string path)=>SFTPLocalFile.Validate(path);
    [SupportedOSPlatform("windows")]
    public Task<SFTPTransfer> TransferFileAsync(bool upload,string localPath,string remotePath,string journalDirectory,CancellationToken token=default)=>TransferCheckedAsync(upload,localPath,remotePath,journalDirectory,token);
    [SupportedOSPlatform("windows")]
    async Task<SFTPTransfer> TransferCheckedAsync(bool upload,string localPath,string remotePath,string journalDirectory,CancellationToken token,SFTPBatchItem? expectedSource=null,SFTPDestinationSnapshot? replacement=null)
    {
        ValidateRemoteTransferPath(remotePath);
        localPath=SFTPLocalFile.Validate(localPath);
        if(!Directory.Exists(journalDirectory)) throw new DirectoryNotFoundException("Transfer journal directory must already exist.");
        await Ready.WaitAsync(token).ConfigureAwait(false);
        lock(sftpGate)
        {
            if(sftpClosed || !Running || Volatile.Read(ref disposed)!=0) throw new IOException("SSH session is closed.");
            if(sftpQueue.Count+(directoryRequest==null?0:1)>=8) throw new InvalidOperationException("SFTP queue is full (8 operations).");
            token.ThrowIfCancellationRequested();var task=new SFTPTransfer(token,upload,localPath,remotePath);
            string identity=TransferIdentity();
            sftpQueue.Enqueue(new FileRequest(task,upload,localPath,remotePath,journalDirectory,identity,expectedSource:expectedSource,replacement:replacement));return task;
        }
    }
    [SupportedOSPlatform("windows")]
    sealed class FileRequest(SFTPTransfer task,bool upload,string localPath,string remotePath,string journalDirectory,string identity,SFTPRecoveryRecord? recovery=null,SFTPLocalFile? recoveryGuard=null,SFTPBatchItem? expectedSource=null,RecoveryLease? recoveryLease=null,SFTPDestinationSnapshot? replacement=null) : ISFTPRequest
    {
        const long MaximumSize=1024L*1024*1024*1024;
        readonly byte[] buffer=new byte[65536],compare=new byte[65536];
        readonly List<GCHandle> pins=[];
        readonly IncrementalHash content=IncrementalHash.CreateHash(HashAlgorithmName.SHA256),verification=IncrementalHash.CreateHash(HashAlgorithmName.SHA256),sourceHash=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        readonly Stopwatch idle=Stopwatch.StartNew(),overall=new();
        SFTPLocalFile? local,journalGuard;
        IntPtr subsystem,handle,remotePointer,tempPointer,bufferPointer;
        uint remoteSize,tempSize;
        string temp="",journal="";
        byte[] digest=[];
        long transferred,total,verified,resumeLength,resumed,sourceModified,checkpoint;
        string sourceSHA="";
        Guid TemporaryId=>recovery?.TemporaryId??task.Progress.Id;
        int state,count,offset;
        bool pending,committed,commitAttempt,commitKnown,started,ownsTemporary,finished;
        Exception? failure;
        SSHNative.SFTPAttributes original,partialSnapshot;
        public bool Done=>state==92;
        IntPtr Pin(byte[] bytes) {var pin=GCHandle.Alloc(bytes,GCHandleType.Pinned);pins.Add(pin);return pin.AddrOfPinnedObject();}
        IntPtr PathBytes(string value,out uint size) {var bytes=SFTPPath.Encode(value);size=(uint)bytes.Length;return Pin([..bytes,0]);}
        void Advance(int next) {state=next;pending=false;idle.Restart();}
        void Publish(string phase,string? error=null)
        {
            task.Update(new(task.Progress.Id,phase,transferred,total,ownsTemporary?temp:null,journal.Length==0?null:journal,error,digest.Length==0?null:Convert.ToHexString(digest),resumed));
        }
        void Journal(string phase,string? error=null)
        {
            Publish(phase,error);
            string update=journal+"."+Guid.NewGuid().ToString("N")+".tmp";
            try
            {
                using(var file=new FileStream(update,FileMode.CreateNew,FileAccess.Write,FileShare.None))
                {JsonSerializer.Serialize(file,new {version=replacement==null?2:3,identity,upload,localPath,remotePath,temporary=temp,temporaryId=TemporaryId,sourceLength=recovery?.SourceLength??total,sourceModified=recovery?.SourceModified??sourceModified,sourceSHA256=recovery?.SourceSHA256??sourceSHA,progress=task.Progress});file.Flush(true);}
                File.Move(update,journal,true);
            }
            finally {if(File.Exists(update)) File.Delete(update);}
        }
        IOException Error(string phase,long rc)=>new($"SFTP {phase} failed ({rc}, status {(subsystem==IntPtr.Zero?0:SSHNative.SFTPError(subsystem))}). Temporary state is retained.");
        static void Regular(SSHNative.SFTPAttributes a) {if((a.Flags&13)!=13 || (a.Permissions&0xf000)!=0x8000 || a.Size>MaximumSize) throw new InvalidDataException("Requires a regular remote file with size/time metadata, at most 1 TiB; links are not followed.");}
        void Stable(SSHNative.SFTPAttributes a)
        {
            Regular(a);if(a.Size!=(ulong)total || !upload && a.Modified!=original.Modified) throw new IOException("Remote file changed during transfer; destination not committed.");
        }
        bool Again(long rc) {if(rc==SSHNative.Again) {pending=true;return true;}pending=false;idle.Restart();return false;}
        void CheckAbsent(int rc)
        {
            if(rc==0) throw new IOException("Target already exists; choose a different filename. W4b never overwrites.");
            uint error=SSHNative.SFTPError(subsystem);
            if(error is not (2 or 10)) throw Error("target inspection",rc);
        }
        void CheckReplacement(int rc,SSHNative.SFTPAttributes attrs)
        {
            if(rc!=0)throw Error("replacement inspection",rc);Regular(attrs);
            if(replacement!=new SFTPDestinationSnapshot(checked((long)attrs.Size),checked((long)attrs.Modified),attrs.Permissions))throw new IOException("Replacement destination changed; confirm a new conflict decision.");
        }
        public bool Step(IntPtr session)
        {
            if(Done) return false;
            if(started && (idle.Elapsed>TimeSpan.FromSeconds(20) || overall.Elapsed>TimeSpan.FromHours(24))) throw new TimeoutException("SFTP transfer stopped making progress; SSH closed to discard incomplete native state.");
            if(task.Token.IsCancellationRequested && !pending && !committed && state<90)
            {failure=new OperationCanceledException(task.Token);Advance(handle!=IntPtr.Zero?90:subsystem!=IntPtr.Zero?91:92);}
            if(Done) {Finish();return true;}
            try
            {
                int rc;nint n;
                switch(state)
                {
                    case 0:
                        started=true;overall.Start();
                        local=new(localPath);
                        if(upload) {local.OpenSource();total=local.File!.Length;if(total>MaximumSize) throw new IOException("Local source exceeds 1 TiB.");}
                        else if(replacement!=null){if(LocalDestination(localPath)!=replacement)throw new IOException("Replacement destination changed; confirm a new conflict decision.");}
                        else if(File.Exists(localPath) || Directory.Exists(localPath)) throw new IOException("Target already exists; choose another filename.");
                        temp=upload?SFTPPath.Join(SFTPPath.Parent(remotePath),".ion-transfer-"+TemporaryId.ToString("N")+".part"):Path.Combine(Path.GetDirectoryName(localPath)!,".ion-transfer-"+TemporaryId.ToString("N")+".part");
                        if(recovery!=null)temp=recovery.Temporary;
                        if(upload)sourceModified=File.GetLastWriteTimeUtc(localPath).Ticks;
                        journal=Path.Combine(Path.GetFullPath(journalDirectory),"sftp-transfer-"+task.Progress.Id.ToString("N")+".json");
                        journalGuard=new(journal);
                        using(var initial=new FileStream(journal,FileMode.CreateNew,FileAccess.Write,FileShare.None)) {JsonSerializer.Serialize(initial,new {version=1,identity,upload,localPath,remotePath,temporary=temp,phase="Starting"});initial.Flush(true);}
                        remotePointer=PathBytes(remotePath,out remoteSize);if(upload) tempPointer=PathBytes(temp,out tempSize);bufferPointer=Pin(buffer);
                        Journal("Connecting");Advance(1);return true;
                    case 1:
                        if(SSHNative.SFTPAttributesSize()!=Marshal.SizeOf<SSHNative.SFTPAttributes>()) throw new IOException("SFTP ABI mismatch.");
                        subsystem=SSHNative.SFTPInit(session);
                        if(subsystem==IntPtr.Zero) {rc=SSHNative.Errno(session);if(Again(rc))return false;throw Error("subsystem",rc);}
                        Advance(2);return true;
                    case 2:
                        rc=SSHNative.SFTPLstat(subsystem,remotePointer,remoteSize,out original);if(Again(rc))return false;
                        if(upload){if(replacement==null)CheckAbsent(rc);else CheckReplacement(rc,original);}
                        else {if(rc!=0)throw Error("source inspection",rc);Regular(original);total=(long)original.Size;sourceModified=checked((long)original.Modified);if(recovery==null)local!.CreateTemporary(temp);else local!.OpenTemporary(temp);ownsTemporary=true;resumeLength=local.File!.Length;}
                        if(recovery!=null && (total!=recovery.SourceLength || sourceModified!=recovery.SourceModified))throw new IOException("Recovery source size/time changed; no append performed.");
                        if(expectedSource!=null && (total!=expectedSource.Size || sourceModified!=expectedSource.Modified))throw new IOException("Planned source changed before the transfer acquired it.");
                        Journal("Transferring");Advance(recovery!=null && upload?20:3);return true;
                    case 20:
                        rc=SSHNative.SFTPLstat(subsystem,tempPointer,tempSize,out partialSnapshot);if(Again(rc))return false;
                        if(rc!=0)throw Error("recovery temporary inspection",rc);Regular(partialSnapshot);Advance(3);return true;
                    case 3:
                        handle=SSHNative.SFTPFile(subsystem,upload?tempPointer:remotePointer,upload?tempSize:remoteSize,upload?(recovery==null?1:2):0);
                        if(handle==IntPtr.Zero) {rc=SSHNative.Errno(session);if(Again(rc))return false;throw Error("open file",rc);}
                        if(upload) ownsTemporary=true;Advance(4);return true;
                    case 4:
                        rc=SSHNative.SFTPFstat(handle,out var initialAttrs);if(Again(rc))return false;
                        if(rc!=0)throw Error("opened file inspection",rc);
                        Regular(initialAttrs);if(recovery!=null && upload && (initialAttrs.Size!=partialSnapshot.Size || initialAttrs.Modified!=partialSnapshot.Modified || initialAttrs.Permissions!=partialSnapshot.Permissions))throw new IOException("Recovery temporary changed while opening.");
                        if(upload) {if(recovery==null && initialAttrs.Size!=0)throw new IOException("Exclusive temporary file is not empty.");resumeLength=checked((long)initialAttrs.Size);} else Stable(initialAttrs);
                        if(resumeLength>total)throw new IOException("Recovery fragment exceeds the source; no append performed.");
                        Publish("HashingSource");Advance(17);return true;
                    case 17:
                        if(upload)n=local!.File!.Read(buffer);
                        else{n=SSHNative.SFTPRead(handle,bufferPointer,(nuint)buffer.Length);if(Again(n))return false;if(n<0)throw Error("source fingerprint",n);}
                        if(n>0){verified+=(long)n;if(verified>total)throw new IOException("Source grew during fingerprinting.");sourceHash.AppendData(buffer,0,(int)n);idle.Restart();return true;}
                        if(verified!=total)throw new IOException("Source size changed during fingerprinting.");
                        sourceSHA=Convert.ToHexString(sourceHash.GetHashAndReset());
                        if(expectedSource?.SHA256 is string plannedSHA && sourceSHA!=plannedSHA)throw new IOException("Source content changed since synchronization preview; target not committed.");
                        if(recovery!=null && !string.Equals(sourceSHA,recovery.SourceSHA256,StringComparison.Ordinal))throw new IOException("Recovery source SHA-256 changed; no append performed.");
                        verified=0;if(upload)local!.File!.Position=0;else SSHNative.SFTPRewind(handle);
                        Journal(recovery==null?"Transferring":"CheckingPartial");Advance(recovery==null?5:18);return true;
                    case 18:
                        if(transferred==resumeLength){SSHNative.SFTPSeek(handle,(ulong)transferred);resumed=transferred;Journal("Transferring");Advance(5);return true;}
                        n=SSHNative.SFTPRead(handle,bufferPointer,(nuint)Math.Min(buffer.Length,resumeLength-transferred));if(Again(n))return false;
                        if(n<=0)throw Error("recovery fragment read",n);
                        local!.File!.ReadExactly(compare.AsSpan(0,(int)n));
                        if(!buffer.AsSpan(0,(int)n).SequenceEqual(compare.AsSpan(0,(int)n)))throw new IOException("Recovery fragment differs from verified source; no append performed.");
                        content.AppendData(buffer,0,(int)n);transferred+=(long)n;Publish("CheckingPartial");return true;
                    case 5:
                        if(upload)
                        {
                            if(count==0)
                            {
                                count=local!.File!.Read(buffer);offset=0;
                                if(count==0) {if(transferred!=total)throw new IOException("Local source changed.");digest=content.GetHashAndReset();Advance(6);return true;}

                            }
                            n=SSHNative.SFTPWrite(handle,bufferPointer+offset,(nuint)(count-offset));if(Again(n))return false;
                            if(n<=0)throw Error("write",n);content.AppendData(buffer,offset,(int)n);offset+=(int)n;transferred+=(long)n;if(offset==count)count=0;
                        }
                        else
                        {
                            n=SSHNative.SFTPRead(handle,bufferPointer,(nuint)buffer.Length);if(Again(n))return false;
                            if(n<0)throw Error("read",n);
                            if(n==0) {if(transferred!=total)throw new IOException("Remote source size changed.");digest=content.GetHashAndReset();Advance(6);return true;}
                            if(transferred+(long)n>total)throw new IOException("Remote source grew.");
                            local!.File!.Write(buffer,0,(int)n);content.AppendData(buffer,0,(int)n);transferred+=(long)n;
                        }
                        if(transferred-checkpoint>=1024*1024){if(!upload)local!.File!.Flush(true);Journal("Transferring");checkpoint=transferred;}else Publish("Transferring");return true;
                    case 6:
                        if(Convert.ToHexString(digest)!=sourceSHA)throw new IOException("Source content changed since fingerprinting; target not committed.");
                        rc=SSHNative.SFTPFstat(handle,out var attrs);if(Again(rc))return false;if(rc!=0)throw Error("file inspection",rc);Stable(attrs);
                        if(!upload) {local!.File!.Flush(true);local.File.Position=0;}
                        SSHNative.SFTPRewind(handle);Publish("Verifying");Advance(8);return true;
                    case 8:
                        n=SSHNative.SFTPRead(handle,bufferPointer,(nuint)buffer.Length);if(Again(n))return false;
                        if(n<0)throw Error("read-back verification",n);
                        if(n>0)
                        {
                            verified+=(long)n;if(verified>total)throw new IOException("Verification source grew.");
                            verification.AppendData(buffer,0,(int)n);
                            if(!upload) {local!.File!.ReadExactly(compare.AsSpan(0,(int)n));if(!buffer.AsSpan(0,(int)n).SequenceEqual(compare.AsSpan(0,(int)n)))throw new IOException("Local temporary file verification failed.");}
                            Publish("Verifying");return true;
                        }
                        if(verified!=total || !CryptographicOperations.FixedTimeEquals(digest,verification.GetHashAndReset()))throw new IOException("SHA-256 read-back verification failed; target not committed.");
                        Advance(9);return true;
                    case 9:
                        rc=SSHNative.SFTPFstat(handle,out var finalAttrs);if(Again(rc))return false;if(rc!=0)throw Error("verified file inspection",rc);Stable(finalAttrs);Advance(10);return true;
                    case 10:
                        rc=SSHNative.SFTPClose(handle);if(Again(rc))return false;handle=IntPtr.Zero;if(rc!=0)throw Error("close verified file",rc);Advance(11);return true;
                    case 11:
                        if(upload) {rc=SSHNative.SFTPLstat(subsystem,remotePointer,remoteSize,out var destination);if(Again(rc))return false;if(replacement==null)CheckAbsent(rc);else CheckReplacement(rc,destination);}
                        Advance(12);return true;
                    case 12:
                        if(!commitAttempt) {Journal("CommitPending");commitAttempt=true;}
                        if(upload) {rc=replacement==null?SSHNative.SFTPCommit(subsystem,tempPointer,tempSize,remotePointer,remoteSize):SSHNative.SFTPReplace(subsystem,tempPointer,tempSize,remotePointer,remoteSize);if(Again(rc))return false;commitKnown=rc is 0 or -31;if(rc!=0)throw Error("no-overwrite rename",rc);}
                        else {commitKnown=true;if(replacement!=null&&LocalDestination(localPath)!=replacement)throw new IOException("Replacement destination changed; original retained.");local!.Commit(temp,replacement!=null);}
                        committed=true;ownsTemporary=false;Advance(91);return true;
                    case 90:
                        rc=SSHNative.SFTPClose(handle);if(Again(rc))return false;handle=IntPtr.Zero;Advance(91);return true;
                    case 91:
                        rc=SSHNative.SFTPShutdown(subsystem);if(Again(rc))return false;subsystem=IntPtr.Zero;Advance(92);Finish();return true;
                }
            }
            catch(Exception ex)
            {
                failure=ex;Advance(handle!=IntPtr.Zero?90:subsystem!=IntPtr.Zero?91:92);if(Done)Finish();
            }
            return true;
        }
        void Finish()
        {
            if(finished) return;finished=true;
            string phase=committed?"Completed":commitAttempt && !commitKnown?"OutcomeUnknown":failure is OperationCanceledException?"Cancelled":"Failed";
            string? error=failure?.Message;
            try {if(journal.Length>0) Journal(phase,error);}
            catch(Exception ex) {error=(error==null?"":error+" ")+"Journal update failed: "+ex.GetType().Name;}
            foreach(var resource in new IDisposable?[]{local,journalGuard,recoveryGuard,recoveryLease,content,verification,sourceHash})
                try {resource?.Dispose();} catch(Exception ex) {error=(error??"")+" Cleanup failed: "+ex.GetType().Name;}
            foreach(var pin in pins)if(pin.IsAllocated)pin.Free();pins.Clear();task.End();
            Publish(phase,error);
            if(committed) task.Completion.TrySetResult(task.Progress);
            else if(failure is OperationCanceledException) task.Completion.TrySetCanceled();
            else task.Completion.TrySetException(new IOException(error??"SFTP transfer failed; retained state requires inspection."));
        }
        public void Abort()
        {
            try {if(handle!=IntPtr.Zero) {SSHNative.SFTPClose(handle);handle=IntPtr.Zero;}}
            finally
            {
                try {if(subsystem!=IntPtr.Zero) {SSHNative.SFTPShutdown(subsystem);subsystem=IntPtr.Zero;}}
                finally {failure=new IOException("SSH disconnected; temporary state retained. Check the destination before retrying a pending commit.");Advance(92);Finish();}
            }
        }
    }
}
