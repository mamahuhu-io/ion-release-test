using System.Buffers.Binary;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
namespace Ion.Platform;

public sealed partial class SSHSession
{
    readonly string agentPipeName;
    readonly string? agentIdentitySha256;
    sealed class AgentUnavailableException(string message) : IOException(message);
    sealed class AgentWire : IDisposable
    {
        readonly NamedPipeClientStream pipe;
        readonly CancellationToken token;
        public AgentWire(string name,CancellationToken token)
        {
            if(name.Length is < 1 or > 64 || name.Any(c=>!char.IsAsciiLetterOrDigit(c) && c is not '-' and not '_' and not '.')) throw new InvalidDataException("Invalid agent pipe name.");
            this.token=token;
            pipe=new NamedPipeClientStream(".",name,PipeDirection.InOut,PipeOptions.Asynchronous,System.Security.Principal.TokenImpersonationLevel.Identification);
            try { pipe.ConnectAsync(2000,token).GetAwaiter().GetResult(); }
            catch(TimeoutException) { pipe.Dispose(); throw new AgentUnavailableException("Windows OpenSSH agent is unavailable; start ssh-agent or choose another authentication method."); }
            catch(IOException) { pipe.Dispose(); throw new AgentUnavailableException("Windows OpenSSH agent pipe is unavailable."); }
            catch { pipe.Dispose(); throw; }
        }
        public byte[] Request(byte[] message) => RequestAsync(message).GetAwaiter().GetResult();
        async Task<byte[]> RequestAsync(byte[] message)
        {
            using var deadline=CancellationTokenSource.CreateLinkedTokenSource(token); deadline.CancelAfter(TimeSpan.FromSeconds(5));
            if(message.Length is 0 or > 256*1024) throw new InvalidDataException("Agent request too large.");
            try
            {
            byte[] header=new byte[4]; BinaryPrimitives.WriteUInt32BigEndian(header,(uint)message.Length);
            await pipe.WriteAsync(header,deadline.Token).ConfigureAwait(false); await pipe.WriteAsync(message,deadline.Token).ConfigureAwait(false); await pipe.FlushAsync(deadline.Token).ConfigureAwait(false);
            await pipe.ReadExactlyAsync(header,deadline.Token).ConfigureAwait(false); uint size=BinaryPrimitives.ReadUInt32BigEndian(header);
            if(size is 0 or > 256*1024) throw new InvalidDataException("Agent response exceeds 256 KiB.");
            byte[] bytes=new byte[size]; await pipe.ReadExactlyAsync(bytes,deadline.Token).ConfigureAwait(false); return bytes;
            } catch(OperationCanceledException) when(!token.IsCancellationRequested) { throw new TimeoutException("Windows OpenSSH agent did not respond within five seconds."); }
        }
        public void Dispose()=>pipe.Dispose();
    }
    ref struct WireReader(ReadOnlySpan<byte> bytes)
    {
        ReadOnlySpan<byte> rest=bytes;
        public byte Byte() { if(rest.Length<1) throw new InvalidDataException("Truncated agent packet."); byte b=rest[0];rest=rest[1..];return b; }
        public uint Number() { if(rest.Length<4) throw new InvalidDataException("Truncated agent packet."); uint n=BinaryPrimitives.ReadUInt32BigEndian(rest);rest=rest[4..];return n; }
        public ReadOnlySpan<byte> String() { uint n=Number(); if(n>(uint)rest.Length) throw new InvalidDataException("Truncated agent string."); var value=rest[..(int)n];rest=rest[(int)n..];return value; }
        public void End() { if(rest.Length!=0) throw new InvalidDataException("Trailing agent packet data."); }
    }
    static void WireString(Stream s,ReadOnlySpan<byte> bytes) { Span<byte> n=stackalloc byte[4]; BinaryPrimitives.WriteUInt32BigEndian(n,(uint)bytes.Length);s.Write(n);s.Write(bytes); }
    void AuthenticateAgent(IntPtr session,byte[] user)
    {
        using var agent=new AgentWire(agentPipeName,cancel.Token);
        var identities=new WireReader(agent.Request([11]));
        if(identities.Byte()!=12) throw new AgentUnavailableException("Agent refused identity listing.");
        uint count=identities.Number(); if(count>64) throw new InvalidDataException("Agent returned too many identities; load only needed keys.");
        var keys=new List<byte[]>();
        for(uint i=0;i<count;i++)
        {
            byte[] blob=identities.String().ToArray(); _=identities.String();
            if(blob.Length is < 4 or > 16384) throw new InvalidDataException("Agent key too large.");
            string fingerprint="SHA256:"+Convert.ToBase64String(SHA256.HashData(blob)).TrimEnd('=');
            if(agentIdentitySha256==null || fingerprint==agentIdentitySha256) keys.Add(blob);
        }
        identities.End();
        foreach(byte[] publicKey in keys)
        {
            var keyReader=new WireReader(publicKey); string type=Encoding.UTF8.GetString(keyReader.String());
            if(type is not ("ssh-ed25519" or "ssh-rsa" or "ecdsa-sha2-nistp256" or "ecdsa-sha2-nistp384" or "ecdsa-sha2-nistp521")) continue;
            Exception? signError=null;
            SSHNative.SignCallback callback=(IntPtr s,out IntPtr signature,out nuint signatureSize,IntPtr data,nuint dataSize,IntPtr context)=>
            {
                signature=IntPtr.Zero; signatureSize=0;
                try
                {
                    cancel.Token.ThrowIfCancellationRequested(); if(dataSize>256*1024) throw new InvalidDataException("Agent signing input too large.");
                    byte[] input=new byte[(int)dataSize]; Marshal.Copy(data,input,0,input.Length);
                    var request=new WireReader(input); _=request.String(); if(request.Byte()!=50) throw new InvalidDataException("Invalid signing request."); _=request.String(); _=request.String(); _=request.String(); if(request.Byte()!=1) throw new InvalidDataException("Invalid signing request.");
                    string algorithm=Encoding.UTF8.GetString(request.String()); if(!request.String().SequenceEqual(publicKey)) throw new InvalidDataException("Agent key mismatch."); request.End();
                    uint flags=algorithm switch { "rsa-sha2-512"=>4,"rsa-sha2-256"=>2,"ssh-ed25519" or "ecdsa-sha2-nistp256" or "ecdsa-sha2-nistp384" or "ecdsa-sha2-nistp521"=>0,_=>throw new InvalidDataException("Agent signature algorithm is not allowed.") };
                    using var payload=new MemoryStream(); payload.WriteByte(13); WireString(payload,publicKey);WireString(payload,input);Span<byte> f=stackalloc byte[4]; BinaryPrimitives.WriteUInt32BigEndian(f,flags); payload.Write(f);
                    var answer=new WireReader(agent.Request(payload.ToArray())); if(answer.Byte()!=14) throw new AgentUnavailableException("Agent refused signing."); var signed=new WireReader(answer.String()); answer.End();
                    if(Encoding.UTF8.GetString(signed.String())!=algorithm) throw new InvalidDataException("Agent signature method mismatch."); var raw=signed.String(); signed.End(); if(raw.Length is 0 or > 16384) throw new InvalidDataException("Invalid agent signature length.");
                    signature=SSHNative.Alloc((nuint)raw.Length); if(signature==IntPtr.Zero) throw new OutOfMemoryException(); Marshal.Copy(raw.ToArray(),0,signature,raw.Length); signatureSize=(nuint)raw.Length; return 0;
                }
                catch(Exception ex) { if(signature!=IntPtr.Zero) SSHNative.FreeMemory(signature); signature=IntPtr.Zero; signatureSize=0; signError=ex; return -1; }
            };
            var pin=GCHandle.Alloc(publicKey,GCHandleType.Pinned);
            try
            {
                try { Retry(()=>SSHNative.PublicKey(session,user,publicKey,(nuint)publicKey.Length,callback),"Windows OpenSSH agent authentication"); if(signError!=null) throw signError; return; }
                catch(IOException) when(signError==null && SSHNative.Errno(session) is -18 or -19) { }
                catch when(signError!=null) { throw signError; }
            }
            finally { pin.Free(); GC.KeepAlive(callback); }
        }
        throw new AgentUnavailableException("No matching agent identity was accepted; unlock/load the required key in Windows OpenSSH agent.");
    }
}
