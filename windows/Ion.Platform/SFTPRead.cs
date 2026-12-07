using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Ion.Platform;

public sealed record SFTPTextPreview(string Path,string Encoding,string Text,int Bytes);
internal sealed record SFTPReadResult(string SHA256,byte[]? Content);

public sealed partial class SSHSession
{
    public const int MaximumPreviewBytes=256*1024;
    public async Task<SFTPTextPreview> PreviewTextAsync(string path,CancellationToken token=default)
    {
        var result=await ReadRemoteAsync(path,MaximumPreviewBytes,true,token).ConfigureAwait(false);
        return DecodePreview(result.Content!,path);
    }
    static SFTPTextPreview DecodePreview(byte[] bytes,string path="")
    {
        string encoding="UTF-8",text;
        if(bytes.AsSpan().StartsWith(new byte[]{0xff,0xfe})) {encoding="UTF-16 LE";text=new UnicodeEncoding(false,true,true).GetString(bytes,2,bytes.Length-2);}
        else if(bytes.AsSpan().StartsWith(new byte[]{0xfe,0xff})) {encoding="UTF-16 BE";text=new UnicodeEncoding(true,true,true).GetString(bytes,2,bytes.Length-2);}
        else {int skip=bytes.AsSpan().StartsWith(new byte[]{0xef,0xbb,0xbf})?3:0;text=new UTF8Encoding(false,true).GetString(bytes,skip,bytes.Length-skip);}
        var safe=new StringBuilder();
        foreach(var rune in text.EnumerateRunes())
        {
            if(Rune.IsControl(rune) && rune.Value is not (9 or 10 or 13))throw new InvalidDataException("Binary/control content cannot be previewed as text.");
            if(rune.Value is >=0x202a and <=0x202e or >=0x2066 and <=0x2069 or 0x200e or 0x200f or 0x2028 or 0x2029)safe.Append("\\u{").Append(rune.Value.ToString("X")).Append('}');
            else safe.Append(rune.ToString());
        }
        return new(path,encoding,safe.ToString(),bytes.Length);
    }
    async Task<SFTPReadResult> ReadRemoteAsync(string path,long maximum,bool content,CancellationToken token)
    {
        ValidateRemoteTransferPath(path);await CheckRemoteParents(path,token).ConfigureAwait(false);
        var request=new ReadRequest(path,maximum,content,token);
        lock(sftpGate)
        {
            if(sftpClosed || !Running || Volatile.Read(ref disposed)!=0)throw new IOException("SSH session closed.");
            if(sftpQueue.Count+(directoryRequest==null?0:1)>=8)throw new InvalidOperationException("SFTP queue is full (8 operations).");
            token.ThrowIfCancellationRequested();sftpQueue.Enqueue(request);
        }
        return await request.Result.Task.ConfigureAwait(false);
    }
    sealed class ReadRequest(string path,long maximum,bool content,CancellationToken token):ISFTPRequest
    {
        internal readonly TaskCompletionSource<SFTPReadResult> Result=new(TaskCreationOptions.RunContinuationsAsynchronously);
        readonly byte[] buffer=new byte[65536];readonly List<GCHandle> pins=[];
        readonly IncrementalHash hash=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);
        readonly MemoryStream? output=content?new():null;
        readonly Stopwatch overall=new(),idle=new();
        IntPtr subsystem,handle,pathPointer,bufferPointer;uint pathLength;int state;long bytes;bool pending,finished;
        SSHNative.SFTPAttributes snapshot;Exception? failure;SFTPReadResult? value;
        public bool Done=>state==9;
        void Advance(int next){state=next;pending=false;idle.Restart();}
        bool Again(long rc){pending=rc==SSHNative.Again;return pending;}
        void Validate(SSHNative.SFTPAttributes attrs)
        {
            if((attrs.Flags&13)!=13 || (attrs.Permissions&0xf000)!=0x8000 || attrs.Size>(ulong)maximum)throw new InvalidDataException($"Requires a regular file of at most {maximum} bytes; links are refused.");
        }
        void Stable(SSHNative.SFTPAttributes attrs){Validate(attrs);if(attrs.Size!=snapshot.Size || attrs.Modified!=snapshot.Modified || attrs.Permissions!=snapshot.Permissions)throw new IOException("Remote file changed during read.");}
        IntPtr Pin(byte[] data){var pin=GCHandle.Alloc(data,GCHandleType.Pinned);pins.Add(pin);return pin.AddrOfPinnedObject();}
        public bool Step(IntPtr session)
        {
            if(finished)return false;
            if(!overall.IsRunning){overall.Start();idle.Start();}
            if(idle.Elapsed>TimeSpan.FromSeconds(20) || overall.Elapsed>TimeSpan.FromHours(24))throw new TimeoutException("SFTP read timed out.");
            if(token.IsCancellationRequested && !pending && state<7){failure=new OperationCanceledException(token);Advance(handle!=IntPtr.Zero?7:subsystem!=IntPtr.Zero?8:9);}
            if(Done){Finish();return true;}
            try
            {
                if(pathPointer==IntPtr.Zero){var encoded=SFTPPath.Encode(path);pathLength=(uint)encoded.Length;pathPointer=Pin(encoded);bufferPointer=Pin(buffer);}
                int rc;
                switch(state)
                {
                    case 0:
                        subsystem=SSHNative.SFTPInit(session);if(subsystem==IntPtr.Zero){if(Again(SSHNative.Errno(session)))return false;throw new IOException("Cannot open SFTP read subsystem.");}Advance(1);break;
                    case 1:
                        rc=SSHNative.SFTPLstat(subsystem,pathPointer,pathLength,out snapshot);if(Again(rc))return false;if(rc!=0)throw new IOException("Cannot inspect remote read source.");Validate(snapshot);Advance(2);break;
                    case 2:
                        handle=SSHNative.SFTPFile(subsystem,pathPointer,pathLength,0);if(handle==IntPtr.Zero){if(Again(SSHNative.Errno(session)))return false;throw new IOException("Cannot open remote read source.");}Advance(3);break;
                    case 3:
                        rc=SSHNative.SFTPFstat(handle,out var opened);if(Again(rc))return false;if(rc!=0)throw new IOException("Cannot inspect opened remote source.");Stable(opened);Advance(4);break;
                    case 4:
                        nint count=SSHNative.SFTPRead(handle,bufferPointer,(nuint)buffer.Length);if(Again(count))return false;if(count<0)throw new IOException("Remote read failed.");
                        if(count>0){bytes+=(long)count;if(bytes>(long)snapshot.Size || bytes>maximum)throw new IOException("Remote file grew during read.");hash.AppendData(buffer,0,(int)count);output?.Write(buffer,0,(int)count);idle.Restart();break;}
                        if(bytes!=(long)snapshot.Size)throw new IOException("Remote file shrank during read.");Advance(5);break;
                    case 5:
                        rc=SSHNative.SFTPFstat(handle,out var final);if(Again(rc))return false;if(rc!=0)throw new IOException("Cannot verify remote read source.");Stable(final);Advance(6);break;
                    case 6:
                        rc=SSHNative.SFTPLstat(subsystem,pathPointer,pathLength,out var named);if(Again(rc))return false;if(rc!=0)throw new IOException("Remote read path disappeared.");Stable(named);value=new(Convert.ToHexString(hash.GetHashAndReset()),output?.ToArray());Advance(7);break;
                    case 7:
                        rc=SSHNative.SFTPClose(handle);if(Again(rc))return false;handle=IntPtr.Zero;if(rc!=0)failure??=new IOException("Remote read close failed.");Advance(8);break;
                    case 8:
                        rc=SSHNative.SFTPShutdown(subsystem);if(Again(rc))return false;subsystem=IntPtr.Zero;if(rc!=0)failure??=new IOException("Remote read shutdown failed.");Advance(9);Finish();break;
                }
            }
            catch(Exception ex){failure=ex;Advance(handle!=IntPtr.Zero?7:subsystem!=IntPtr.Zero?8:9);if(Done)Finish();}
            return true;
        }
        void Finish(){if(finished)return;finished=true;foreach(var pin in pins)pin.Free();hash.Dispose();output?.Dispose();if(failure is OperationCanceledException)Result.TrySetCanceled(token);else if(failure!=null)Result.TrySetException(failure);else Result.TrySetResult(value!);}
        public void Abort(){try{if(handle!=IntPtr.Zero)SSHNative.SFTPClose(handle);}finally{handle=IntPtr.Zero;try{if(subsystem!=IntPtr.Zero)SSHNative.SFTPShutdown(subsystem);}finally{subsystem=IntPtr.Zero;failure=new IOException("SSH disconnected during read.");Advance(9);Finish();}}}
    }
}
