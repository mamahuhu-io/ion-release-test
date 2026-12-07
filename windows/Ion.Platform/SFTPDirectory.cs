using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;

namespace Ion.Platform;

public sealed record SFTPEntry(string Name, ulong? Size, ulong? ModifiedUnixSeconds, uint? Permissions)
{
    public bool IsDirectory => (Permissions.GetValueOrDefault() & 0xf000) == 0x4000;
    public bool IsSymbolicLink => (Permissions.GetValueOrDefault() & 0xf000) == 0xa000;
    // Render remote control characters as escaped text, never markup or commands.
    public static string DisplayName(string value)
    {
        var text=new StringBuilder("\"");
        foreach(var rune in value.EnumerateRunes())
            if(Rune.IsControl(rune) || rune.Value is >=0x202a and <=0x202e or >=0x2066 and <=0x2069 or 0x200e or 0x200f or 0x2028 or 0x2029)
                text.Append("\\u{").Append(rune.Value.ToString("X")).Append('}');
            else { if(rune.Value is 34 or 92) text.Append('\\'); text.Append(rune.ToString()); }
        return text.Append('"').ToString();
    }
    // Plain labels are not shell commands or diagnostic string literals. Preserve
    // real quotes/backslashes, but make controls and directional formatting visible.
    public static string DisplayText(string value)
    {
        var text=new StringBuilder();
        foreach(var rune in value.EnumerateRunes())
            if(Rune.IsControl(rune) || rune.Value is >=0x202a and <=0x202e or >=0x2066 and <=0x2069 or 0x200e or 0x200f or 0x2028 or 0x2029)
                text.Append("\\u{").Append(rune.Value.ToString("X")).Append('}');
            else text.Append(rune.ToString());
        return text.ToString();
    }
    public string Label => $"{(IsDirectory ? UILanguage.L("[目录]","[Directory]") : IsSymbolicLink ? UILanguage.L("[链接]","[Link]") : UILanguage.L("[文件]","[File]"))} {DisplayName(Name)}  {Size?.ToString() ?? "?"}";
}
public sealed record SFTPDirectory(string Path, SFTPEntry[] Entries);
public static class SFTPPath
{
    static readonly UTF8Encoding StrictUTF8 = new(false,true);
    public static byte[] Encode(string path)
    {
        ArgumentNullException.ThrowIfNull(path);
        byte[] bytes=StrictUTF8.GetBytes(path);
        if(bytes.Length is < 1 or > 16384 || path.Contains('\0')) throw new InvalidDataException("Remote path must contain 1–16384 UTF-8 bytes without NUL.");
        return bytes;
    }
    public static string Join(string directory,string name)
    {
        _=Encode(directory);_=Encode(name);
        if(!directory.StartsWith('/') || name is "." or ".." || name.Contains('/')) throw new InvalidDataException("Invalid POSIX directory entry.");
        return directory.TrimEnd('/')+"/"+name;
    }
    public static string Parent(string path)
    {
        _=Encode(path); if(!path.StartsWith('/')) throw new InvalidDataException("Expected absolute POSIX path.");
        string value=path.TrimEnd('/'); int i=value.LastIndexOf('/'); return i<=0?"/":value[..i];
    }
}
public sealed partial class SSHSession
{
    public static int ActiveNativeSFTPSubsystems=>SSHNative.SFTPActive();
    public static int ActiveNativeSFTPHandles=>SSHNative.SFTPHandles();
    readonly object sftpGate=new();
    readonly Queue<ISFTPRequest> sftpQueue=[];
    ISFTPRequest? directoryRequest;
    bool sftpClosed;
    public int PendingSFTPOperations { get { lock(sftpGate) return sftpQueue.Count+(directoryRequest==null?0:1); } }
    public async Task<SFTPDirectory> ListDirectoryAsync(string path=".",CancellationToken token=default)
    {
        _=SFTPPath.Encode(path);
        await Ready.WaitAsync(token).ConfigureAwait(false);
        var request=new DirectoryRequest(path,token);
        lock(sftpGate)
        {
            if(sftpClosed || !Running || Volatile.Read(ref disposed)!=0) throw new IOException("SSH session is closed.");
            if(sftpQueue.Count+(directoryRequest==null?0:1)>=8) throw new InvalidOperationException("SFTP queue is full (8 operations).");
            token.ThrowIfCancellationRequested(); sftpQueue.Enqueue(request);
        }
        // Cancellation completes after in-flight native state and handles are drained.
        return await request.Result.Task.ConfigureAwait(false);
    }
    bool PumpSFTP()
    {
        lock(sftpGate) { if(directoryRequest==null && sftpQueue.TryDequeue(out var next)) directoryRequest=next; }
        if(directoryRequest==null) return false;
        bool progressed=directoryRequest.Step(peers[^1].Session);
        if(directoryRequest.Done) { lock(sftpGate) directoryRequest=null; }
        return progressed;
    }
    void CloseSFTP()
    {
        ISFTPRequest? active;
        lock(sftpGate)
        {
            sftpClosed=true; active=directoryRequest; directoryRequest=null;
            while(sftpQueue.TryDequeue(out var pending)) pending.Abort();
        }
        // Called only by owner worker, after socket shutdown: callbacks fail promptly.
        active?.Abort();
    }
    interface ISFTPRequest { bool Step(IntPtr session); bool Done {get;} void Abort(); }
    sealed class DirectoryRequest(string path,CancellationToken token) : ISFTPRequest
    {
        internal readonly TaskCompletionSource<SFTPDirectory> Result=new(TaskCreationOptions.RunContinuationsAsynchronously);
        readonly List<SFTPEntry> entries=[];
        readonly Stopwatch overall=new(), stepClock=new();
        readonly byte[] output=new byte[16385];
        GCHandle pathPin,outputPin;
        byte[]? encoded;
        IntPtr subsystem,handle;
        string resolved="";
        int state,bytes;
        bool pending,started;
        Exception? failure;
        public bool Done=>state==6;
        void PathBytes(string value)
        {
            if(pathPin.IsAllocated) pathPin.Free();
            encoded=SFTPPath.Encode(value); pathPin=GCHandle.Alloc(encoded,GCHandleType.Pinned);
        }
        void Advance(int value) { state=value;pending=false;stepClock.Restart(); }
        IOException Error(string stage,int rc)=>new($"SFTP {stage} failed ({rc}, status {(subsystem==IntPtr.Zero?0:SSHNative.SFTPError(subsystem))}).");
        public bool Step(IntPtr session)
        {
            if(Done) return false;
            if(!started) {started=true;overall.Start();stepClock.Start();}
            if(overall.Elapsed>TimeSpan.FromMinutes(2) || stepClock.Elapsed>TimeSpan.FromSeconds(20))
                throw new TimeoutException("SFTP protocol operation timed out; close SSH to discard incomplete native state.");
            if(token.IsCancellationRequested && !pending && state<4)
            { failure=new OperationCanceledException(token);Advance(handle!=IntPtr.Zero?4:subsystem!=IntPtr.Zero?5:6); }
            if(Done) { Complete(); return true; }
            try
            {
                if(!outputPin.IsAllocated) { outputPin=GCHandle.Alloc(output,GCHandleType.Pinned);PathBytes(path); }
                int rc;
                switch(state)
                {
                    case 0:
                        if(SSHNative.SFTPAttributesSize()!=Marshal.SizeOf<SSHNative.SFTPAttributes>()) throw new InvalidOperationException("SFTP attribute ABI mismatch.");
                        subsystem=SSHNative.SFTPInit(session);
                        if(subsystem==IntPtr.Zero) { rc=SSHNative.Errno(session); if(rc==SSHNative.Again) {pending=true;return false;} throw Error("subsystem",rc); }
                        Advance(1);return true;
                    case 1:
                        rc=SSHNative.SFTPRealpath(subsystem,pathPin.AddrOfPinnedObject(),(uint)encoded!.Length,outputPin.AddrOfPinnedObject(),16384);
                        if(rc==SSHNative.Again) {pending=true;return false;}
                        if(rc<=0 || rc>=16384) throw Error("realpath",rc);
                        resolved=new UTF8Encoding(false,true).GetString(output,0,rc);
                        if(!resolved.StartsWith('/')) throw new InvalidDataException("Server realpath is not absolute POSIX.");
                        PathBytes(resolved);Advance(2);return true;
                    case 2:
                        handle=SSHNative.SFTPOpenDirectory(subsystem,pathPin.AddrOfPinnedObject(),(uint)encoded!.Length);
                        if(handle==IntPtr.Zero) {rc=SSHNative.Errno(session);if(rc==SSHNative.Again) {pending=true;return false;} throw Error("opendir",rc);}
                        Advance(3);return true;
                    case 3:
                        rc=SSHNative.SFTPReadDirectory(handle,outputPin.AddrOfPinnedObject(),4096,out var attributes);
                        if(rc==SSHNative.Again) {pending=true;return false;}
                        pending=false;stepClock.Restart();
                        if(rc<0) throw Error("readdir",rc);
                        if(rc==0) {Advance(4);return true;}
                        if(rc>=4096) throw new InvalidDataException("SFTP filename exceeds supported 4095 bytes.");
                        string name=new UTF8Encoding(false,true).GetString(output,0,rc);
                        if(name is "." or "..") return true;
                        _=SFTPPath.Join(resolved,name);bytes+=rc;
                        if(entries.Count>=10000 || bytes>4*1024*1024) throw new InvalidDataException("SFTP directory exceeds 10000 entries or 4 MiB of names.");
                        entries.Add(new(name,(attributes.Flags&1)!=0?attributes.Size:null,(attributes.Flags&8)!=0?attributes.Modified:null,(attributes.Flags&4)!=0?attributes.Permissions:null));
                        return true;
                    case 4:
                        rc=SSHNative.SFTPClose(handle);
                        if(rc==SSHNative.Again) {pending=true;return false;}
                        handle=IntPtr.Zero; if(rc!=0) failure??=Error("closedir",rc);Advance(5);return true;
                    case 5:
                        rc=SSHNative.SFTPShutdown(subsystem);
                        if(rc==SSHNative.Again) {pending=true;return false;}
                        subsystem=IntPtr.Zero;
                        if(rc!=0) failure??=new IOException($"SFTP shutdown failed ({rc}).");
                        Advance(6);Complete();return true;
                }
            }
            catch(Exception ex)
            {
                failure=ex;Advance(handle!=IntPtr.Zero?4:subsystem!=IntPtr.Zero?5:6);
                if(Done) Complete();
            }
            return true;
        }
        void Complete()
        {
            if(pathPin.IsAllocated) pathPin.Free();if(outputPin.IsAllocated) outputPin.Free();
            if(token.IsCancellationRequested || failure is OperationCanceledException) Result.TrySetCanceled(token);
            else if(failure!=null) Result.TrySetException(failure);
            else Result.TrySetResult(new(resolved,entries.OrderByDescending(e=>e.IsDirectory).ThenBy(e=>e.Name,StringComparer.Ordinal).ToArray()));
        }
        public void Abort()
        {
            // Socket already closed; native callbacks cannot block on network.
            try { if(handle!=IntPtr.Zero) { SSHNative.SFTPClose(handle);handle=IntPtr.Zero; } }
            finally
            {
                try { if(subsystem!=IntPtr.Zero) {SSHNative.SFTPShutdown(subsystem);subsystem=IntPtr.Zero;} }
                finally { failure=new IOException("SSH session closed during SFTP operation.");Advance(6);Complete(); }
            }
        }
    }
}
