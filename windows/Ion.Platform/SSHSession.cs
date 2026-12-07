using System.Collections.Concurrent;
using System.Diagnostics;
using System.Net.Sockets;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;

namespace Ion.Platform;

public sealed record SSHHostKey(string Hostname, int Port, string Algorithm, byte[] Blob)
{
    public string Fingerprint => "SHA256:" + Convert.ToBase64String(SHA256.HashData(Blob)).TrimEnd('=');
}
public sealed record SSHChallenge(string Title, string Instruction, string[] Prompts, bool[] Echo);
public static class SSHRouting
{
    public static SSHHost[] Resolve(SSHDocument document, string alias)
    {
        var hosts = document.Hosts.ToDictionary(h => h.Connection.Alias, StringComparer.Ordinal);
        var active = new HashSet<string>(StringComparer.Ordinal); var route = new List<SSHHost>(); var reachable = new Dictionary<string, SSHHost>(StringComparer.Ordinal);
        void Visit(string name, int depth)
        {
            if (depth > 8 || !active.Add(name)) throw new InvalidDataException("Jump cycle or depth exceeds eight hops.");
            if (!hosts.TryGetValue(name, out var host)) throw new InvalidDataException("Missing jump host: " + name);
            reachable[name] = host;
            foreach (string jump in SSHDocument.Jumps(host.Connection.ProxyJump)) Visit(jump, depth + 1);
            active.Remove(name);
            if (route.LastOrDefault()?.Connection.Alias == name) return;
            if (route.Any(h => h.Connection.Alias == name) || route.Count >= 9) throw new InvalidDataException("Ambiguous or excessive jump chain.");
            route.Add(host);
        }
        Visit(alias, 0);
        ProductPolicy.Validate(new { version = 1, hosts = reachable.Values.Select(h => new { alias = h.Connection.Alias, jumps = SSHDocument.Jumps(h.Connection.ProxyJump) }) });
        return route.ToArray();
    }
}
// A single worker owns all native sessions and nested direct-tcpip channels.
// Public methods only enqueue bounded bytes/resize or request cancellation.
public sealed partial class SSHSession : IDisposable
{
    readonly CancellationTokenSource cancel;
    readonly ConcurrentQueue<byte[]> input = new(), output = new();
    readonly TaskCompletionSource ready = new(TaskCreationOptions.RunContinuationsAsynchronously);
    readonly SSHHost[] route;
    readonly Func<SSHHostKey, CancellationToken, Task<bool>> verify;
    readonly Func<SSHChallenge, CancellationToken, Task<string[]?>> prompt;
    readonly List<Peer> peers = [];
    readonly List<GCHandle> pins = [];
    readonly UTF8Encoding utf8 = new(false, true);
    Socket? socket;
    int inputSize, outputSize, disposed;
    public static int ActiveNativeSessions => SSHNative.Active();
    readonly uint keepaliveSeconds;
    readonly TimeSpan receiveTimeout;
    public RemoteDirectoryTracker RemoteDirectory {get;}
    public string DirectoryInitialization {get;private set;}="pending";
    public int BufferedOutputBytes => Volatile.Read(ref outputSize);
    long requestedSize = ((long)80 << 32) | 24;
    volatile bool running = true;
    public bool Running => running;
    public SSHConnection Destination=>route[^1].Connection;
    public string FileEndpointLabel {get {var c=route[^1].Connection;return SFTPEntry.DisplayText(c.Alias)+" · "+SFTPEntry.DisplayText((c.User.Length==0?Environment.UserName:c.User)+"@"+c.Hostname+":"+c.Port);}}
    public string Status { get; private set; } = "Connecting";
    public int? ExitCode { get; private set; }
    public Task Ready => ready.Task;
    public Task Completion { get; }
    public Exception? Failure {get;private set;}
    public SSHSession(SSHHost[] route, Func<SSHHostKey, CancellationToken, Task<bool>> verify, Func<SSHChallenge, CancellationToken, Task<string[]?>> prompt, CancellationToken token = default, string agentPipeName = "openssh-ssh-agent", string? agentIdentitySha256 = null, uint keepaliveSeconds = 30, TimeSpan? receiveTimeout = null)
    {
        if (route.Length is < 1 or > 9) throw new ArgumentException("Invalid route.");
        foreach (var host in route)
        {
            SSHDocument.ConnectionCheck(host.Connection);
            if (host.Authentication is not ("automatic" or "password" or "privateKey" or "agent")) throw new InvalidDataException("Unsupported authentication.");
            foreach (var secret in new[] { host.Password,host.KeyPassphrase }) if (secret != null && (new UTF8Encoding(false,true).GetByteCount(secret)>4096 || secret.IndexOfAny(['\r','\n','\0'])>=0)) throw new InvalidDataException("Invalid credential.");
        }
        if(keepaliveSeconds is < 2 or > 300 || receiveTimeout.HasValue && receiveTimeout.Value < TimeSpan.FromSeconds(3)) throw new ArgumentOutOfRangeException();
        this.keepaliveSeconds=keepaliveSeconds; this.receiveTimeout=receiveTimeout ?? TimeSpan.FromSeconds(90);
        this.agentPipeName=agentPipeName; this.agentIdentitySha256=agentIdentitySha256;
        this.route = route.ToArray(); this.verify = verify; this.prompt = prompt; cancel = CancellationTokenSource.CreateLinkedTokenSource(token);
        RemoteDirectory=new(this.route[^1].Connection.Alias,this.route[^1].Connection.Hostname);
        Completion = Task.Run(Run);
    }
    public bool Send(ReadOnlySpan<byte> bytes)
    {
        if (!running || bytes.Length > 65536) return false;
        if (Interlocked.Add(ref inputSize, bytes.Length) > 256 * 1024) { Interlocked.Add(ref inputSize, -bytes.Length); return false; }
        RemoteDirectory.Input();input.Enqueue(bytes.ToArray()); return true;
    }
    public bool TryRead(out byte[] bytes) { if (!output.TryDequeue(out bytes!)) return false; Interlocked.Add(ref outputSize, -bytes.Length); return true; }
    public void Resize(int cols, int rows) { if (cols is < 1 or > 1000 || rows is < 1 or > 1000) throw new ArgumentOutOfRangeException(); Interlocked.Exchange(ref requestedSize, ((long)cols << 32) | (uint)rows); }
    void Wait() { cancel.Token.ThrowIfCancellationRequested(); Thread.Sleep(5); }
    int Retry(Func<int> call, string stage)
    {
        var clock = Stopwatch.StartNew();
        while (true) { cancel.Token.ThrowIfCancellationRequested(); int rc = call(); if (rc == 0) return rc; if (rc != SSHNative.Again && stage.EndsWith("authentication",StringComparison.Ordinal))throw new SSHConnectionFailure("authentication"); if (rc != SSHNative.Again) throw new IOException($"SSH {stage} failed ({rc})."); if (clock.Elapsed > TimeSpan.FromSeconds(20)) throw new TimeoutException("SSH " + stage + " timed out."); Wait(); }
    }
    IntPtr Pointer(Peer peer, Func<IntPtr> call, string stage)
    {
        IntPtr value = IntPtr.Zero; Retry(() => { value = call(); return value == IntPtr.Zero ? SSHNative.Errno(peer.Session) is 0 ? -1 : SSHNative.Errno(peer.Session) : 0; }, stage); return value;
    }
    sealed class Peer
    {
        public IntPtr Session, Forward;
        public string Fingerprint="";
        public long ReceivedAt=Stopwatch.GetTimestamp();
        public SSHNative.IoCallback Send = null!, Receive = null!;
        public SSHNative.KeyboardCallback Keyboard = null!;
    }
    unsafe nint Io(Peer peer, bool write, IntPtr bytes, nuint size)
    {
        try
        {
            if (cancel.IsCancellationRequested || size > 1024 * 1024) return -5;
            if (peer.Forward != IntPtr.Zero) { nint rc = write ? SSHNative.Write(peer.Forward, bytes, size) : SSHNative.Read(peer.Forward, 0, bytes, size); if(!write && rc>0) peer.ReceivedAt=Stopwatch.GetTimestamp(); return rc == SSHNative.Again ? -11 : rc < 0 ? -5 : rc; }
            int result=write ? socket!.Send(new ReadOnlySpan<byte>((void*)bytes, (int)size), SocketFlags.None) : socket!.Receive(new Span<byte>((void*)bytes, (int)size), SocketFlags.None);
            if(!write && result>0) peer.ReceivedAt=Stopwatch.GetTimestamp(); return result;
        }
        catch (SocketException ex) when (ex.SocketErrorCode is SocketError.WouldBlock or SocketError.IOPending or SocketError.NoBufferSpaceAvailable) { return -11; }
        catch { return -5; }
    }
    byte[] Pin(byte[] bytes) { pins.Add(GCHandle.Alloc(bytes, GCHandleType.Pinned)); return bytes; }
    void ReleasePins() { foreach (var pin in pins) if (pin.IsAllocated) pin.Free(); pins.Clear(); }
    void Authenticate(Peer peer, SSHHost host)
    {
        byte[] user = Pin(utf8.GetBytes((host.Connection.User.Length == 0 ? Environment.UserName : host.Connection.User) + "\0"));
        uint userLength = (uint)user.Length - 1;
        string methods = "";
        IntPtr list = IntPtr.Zero;
        Retry(() => { list = SSHNative.AuthList(peer.Session, user, userLength); return list != IntPtr.Zero ? 0 : SSHNative.Errno(peer.Session) == SSHNative.Again ? SSHNative.Again : -1; }, "authentication methods");
        methods = Marshal.PtrToStringUTF8(list) ?? "";
        bool Offers(string method) => methods.Split(',').Contains(method, StringComparer.Ordinal);
        if (host.Authentication == "agent") { AuthenticateAgent(peer.Session, user); return; }
        if (host.Authentication == "automatic" && Offers("publickey"))
        { try { AuthenticateAgent(peer.Session,user); return; } catch (AgentUnavailableException) { } }
        if (host.Authentication is "privateKey" or "automatic" && host.Connection.IdentityFile.Length > 0)
        {
            if (host.RequiresKeyBinding == true || !Path.IsPathFullyQualified(host.Connection.IdentityFile)) throw new SSHConnectionFailure("key_binding");
            string path = host.Connection.IdentityFile;
            if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0 || new FileInfo(path).Length > 1024 * 1024) throw new InvalidDataException("Private key is linked or exceeds 1 MiB.");
            byte[] key;
            using(var stream=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.Read)) { if(stream.Length>1024*1024) throw new InvalidDataException("Private key exceeds 1 MiB."); key=Pin(new byte[(int)stream.Length]); stream.ReadExactly(key); }
            byte[] pass = Pin(utf8.GetBytes((host.KeyPassphrase ?? "") + "\0"));
            try
            {
                try { Retry(() => SSHNative.Key(peer.Session, user, userLength, key, (nuint)key.Length, pass), "private key authentication"); return; }
                catch (IOException) when (host.KeyPassphrase == null && SSHNative.Errno(peer.Session) is not (-18 or -19))
                {
                    var answer = prompt(new("Private key", "Encrypted key or key rejected; enter its passphrase to retry.", ["Passphrase"], [false]), cancel.Token).WaitAsync(TimeSpan.FromMinutes(2),cancel.Token).GetAwaiter().GetResult();
                    if (answer == null) throw new OperationCanceledException();
                    byte[] retry = Pin(utf8.GetBytes(answer[0] + "\0")); try { Retry(() => SSHNative.Key(peer.Session, user, userLength, key, (nuint)key.Length, retry), "private key authentication"); return; } finally { CryptographicOperations.ZeroMemory(retry); }
                }
            }
            catch (IOException) when (host.Authentication == "automatic" && SSHNative.Errno(peer.Session) is -18 or -19)
            { /* A server-rejected key may continue to password/keyboard-interactive. Explicit key-only authentication still fails. */ }
            finally { CryptographicOperations.ZeroMemory(key); CryptographicOperations.ZeroMemory(pass); }
        }
        if (host.Authentication == "privateKey") throw new SSHConnectionFailure("key_binding");
        if (Offers("password"))
        {
            string? password = host.Password;
            if (password == null) { var answer = prompt(new("SSH password", "This password is used once and is not saved.", ["Password"], [false]), cancel.Token).WaitAsync(TimeSpan.FromMinutes(2),cancel.Token).GetAwaiter().GetResult(); if (answer == null) throw new OperationCanceledException(); password = answer[0]; }
            byte[] secret = Pin(utf8.GetBytes(password));
            try { Retry(() => SSHNative.Password(peer.Session, user, userLength, secret, (uint)secret.Length), "password authentication"); return; }
            catch (IOException) when (host.Authentication == "automatic" && Offers("keyboard-interactive")) { }
            finally { CryptographicOperations.ZeroMemory(secret); }
        }
        // A password-only profile must not silently widen its authentication policy.
        if (host.Authentication == "password") throw new SSHConnectionFailure("authentication");
        if (Offers("keyboard-interactive"))
        {
            if (SSHNative.PromptSize() != Marshal.SizeOf<SSHNative.Prompt>() || SSHNative.ResponseSize() != 16) throw new InvalidOperationException("SSH challenge ABI mismatch.");
            Exception? callbackError = null;
            peer.Keyboard = (name, nameSize, instruction, instructionSize, count, prompts, responses, _) =>
            {
                try
                {
                    if (count is < 0 or > 16 || nameSize is < 0 or > 4096 || instructionSize is < 0 or > 4096) throw new InvalidDataException("Authentication challenge too large.");
                    string Text(IntPtr pointer, int length) => length is < 0 or > 4096 ? throw new InvalidDataException("Challenge too large.") : Marshal.PtrToStringUTF8(pointer, length) ?? "";
                    var labels = new string[count]; var echo = new bool[count];
                    for (int i = 0; i < count; i++) { var p = Marshal.PtrToStructure<SSHNative.Prompt>(prompts + i * Marshal.SizeOf<SSHNative.Prompt>()); if (p.Length > 4096) throw new InvalidDataException("Challenge too large."); labels[i] = Text(p.Text,(int)p.Length); echo[i] = p.Echo != 0; }
                    var answers = prompt(new(Text(name, nameSize), Text(instruction, instructionSize), labels, echo), cancel.Token).WaitAsync(TimeSpan.FromMinutes(2),cancel.Token).GetAwaiter().GetResult();
                    if (answers == null || answers.Length != count) throw new OperationCanceledException();
                    for (int i = 0; i < count; i++) { byte[] text = utf8.GetBytes(answers[i]); try { if (text.Length > 4096) throw new InvalidDataException("Response too large."); IntPtr dest = SSHNative.Alloc((nuint)text.Length + 1); if (dest == IntPtr.Zero) throw new OutOfMemoryException(); Marshal.Copy(text, 0, dest, text.Length); Marshal.WriteIntPtr(responses + i * 16, dest); Marshal.WriteInt32(responses + i * 16, 8, text.Length); } finally { CryptographicOperations.ZeroMemory(text); } }
                }
                catch (Exception ex) { callbackError = ex; }
            };
            try { Retry(() => SSHNative.Keyboard(peer.Session, user, userLength, peer.Keyboard), "keyboard-interactive authentication"); }
            catch when (callbackError != null) { throw callbackError; }
            if(callbackError != null) throw callbackError;
            return;
        }
        throw new SSHConnectionFailure("authentication");
    }
    unsafe void Run()
    {
        try
        {
            using var connectTimeout = CancellationTokenSource.CreateLinkedTokenSource(cancel.Token); connectTimeout.CancelAfter(TimeSpan.FromSeconds(20));
            socket = new Socket(SocketType.Stream, ProtocolType.Tcp) { NoDelay = true }; try { socket.ConnectAsync(route[0].Connection.Hostname, route[0].Connection.Port, connectTimeout.Token).AsTask().GetAwaiter().GetResult(); } catch(OperationCanceledException) when(!cancel.IsCancellationRequested) { throw new TimeoutException("SSH TCP connection timed out."); } socket.Blocking = false;
            IntPtr parent = IntPtr.Zero;
            for (int routeIndex=0;routeIndex<route.Length;routeIndex++)
            {
                var host = route[routeIndex];
                cancel.Token.ThrowIfCancellationRequested(); var peer = new Peer { Session = SSHNative.New(), Forward = parent }; if (peer.Session == IntPtr.Zero) throw new IOException("SSH initialization failed."); peers.Add(peer);
                peer.Send = (_, bytes, n, flags, context) => Io(peer, true, bytes, n); peer.Receive = (_, bytes, n, flags, context) => Io(peer, false, bytes, n);
                SSHNative.Callbacks(peer.Session, Marshal.GetFunctionPointerForDelegate(peer.Send), Marshal.GetFunctionPointerForDelegate(peer.Receive));
                foreach (var pref in new[] { (0,"curve25519-sha256,curve25519-sha256@libssh.org,ecdh-sha2-nistp256,ecdh-sha2-nistp384,ecdh-sha2-nistp521,diffie-hellman-group16-sha512,diffie-hellman-group14-sha256"), (1,"ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256"), (2,"chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes128-ctr"), (3,"chacha20-poly1305@openssh.com,aes256-gcm@openssh.com,aes128-gcm@openssh.com,aes256-ctr,aes128-ctr"), (4,"hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,hmac-sha2-256,hmac-sha2-512"), (5,"hmac-sha2-256-etm@openssh.com,hmac-sha2-512-etm@openssh.com,hmac-sha2-256,hmac-sha2-512"), (10,"ssh-ed25519,ecdsa-sha2-nistp256,ecdsa-sha2-nistp384,ecdsa-sha2-nistp521,rsa-sha2-512,rsa-sha2-256") }) if (SSHNative.Preference(peer.Session, pref.Item1, pref.Item2) != 0) throw new IOException("Required SSH algorithms unavailable.");
                Status = "Handshake: " + host.Connection.Alias; Retry(() => SSHNative.Handshake(peer.Session, (nuint)socket.Handle), "handshake");
                IntPtr key = SSHNative.Hostkey(peer.Session, out nuint size, out int type); if (key == IntPtr.Zero || size is < 4 or > 16384) throw new IOException("Missing server host key."); var blob = new byte[(int)size]; Marshal.Copy(key, blob, 0, blob.Length);
                string algorithm = Marshal.PtrToStringUTF8(SSHNative.Methods(peer.Session, 1)) ?? "unknown";
                Status = "Host key: " + host.Connection.Alias;
                if (!verify(new(host.Connection.Hostname, host.Connection.Port, algorithm, blob), cancel.Token).WaitAsync(TimeSpan.FromMinutes(2),cancel.Token).GetAwaiter().GetResult()) throw new SSHConnectionFailure("host_key");
                peer.Fingerprint="SHA256:"+Convert.ToBase64String(System.Security.Cryptography.SHA256.HashData(blob)).TrimEnd('=');
                SSHNative.AliveConfig(peer.Session,keepaliveSeconds);
                Status = "Authenticating: " + host.Connection.Alias; Authenticate(peer, host); ReleasePins(); route[routeIndex] = host with { Password = null, KeyPassphrase = null };
                if (routeIndex < route.Length-1) { var next = route[routeIndex + 1].Connection; parent = Pointer(peer, () => SSHNative.Forward(peer.Session, next.Hostname, next.Port), "direct-tcpip jump"); }
            }
            var last = peers[^1]; bool integrate=Environment.GetEnvironmentVariable("ION_SFTP_DIRECTORY_FOLLOW")!="0"&&SupportsDirectoryIntegration(last);
            IntPtr channel=Pointer(last,()=>SSHNative.Channel(last.Session),"session channel");long initial=Interlocked.Read(ref requestedSize);
            Retry(() => SSHNative.Pty(channel, (int)(initial >> 32), (int)initial), "PTY");
            if(integrate)
            {
                int rc=0;string command=SSHDirectoryIntegration.Command(RemoteDirectory.PrepareStartupCommand(),RemoteDirectory.StartupFailureReport);
                Retry(()=>{rc=SSHNative.Exec(channel,command);return rc==-22?0:rc;},"directory shell startup");
                if(rc==-22)
                {
                    RemoteDirectory.AbandonPreparation();Retry(()=>SSHNative.ChannelFree(channel),"denied startup cleanup");
                    channel=Pointer(last,()=>SSHNative.Channel(last.Session),"fallback shell channel");
                    Retry(()=>SSHNative.Pty(channel,(int)(initial>>32),(int)initial),"fallback PTY");integrate=false;
                }
            }
            if(!integrate)Retry(()=>SSHNative.Shell(channel),"shell");
            DirectoryInitialization=integrate?"automatic":Environment.GetEnvironmentVariable("ION_SFTP_DIRECTORY_FOLLOW")=="0"?"disabled":"unsupported";
            Status = "Connected"; ready.TrySetResult();
            byte[] buffer = new byte[32768]; GCHandle bufferPin = GCHandle.Alloc(buffer, GCHandleType.Pinned); byte[]? pending = null; GCHandle pendingPin = default; int offset = 0; long resized = initial, resizing = 0; var progress = Stopwatch.StartNew(); long aliveAt=0; bool backpressured=false; foreach(var peer in peers) peer.ReceivedAt=Stopwatch.GetTimestamp();
            try
            {
                while (!cancel.IsCancellationRequested)
                {
                    bool changed = false;
                    bool full=Volatile.Read(ref outputSize)>=4*1024*1024;
                    if(backpressured && !full) foreach(var peer in peers) peer.ReceivedAt=Stopwatch.GetTimestamp();
                    backpressured=full;
                    if (Volatile.Read(ref outputSize) < 4 * 1024 * 1024)
                        for (int stream = 0; stream <= 1; stream++) { nint n = SSHNative.Read(channel, stream, bufferPin.AddrOfPinnedObject(), (nuint)buffer.Length); if (n > 0) { byte[] data = buffer.AsSpan(0,(int)n).ToArray(); RemoteDirectory.Observe(data,stream); Interlocked.Add(ref outputSize,data.Length); output.Enqueue(data); changed = true; } else if (n < 0 && n != SSHNative.Again) throw new IOException($"SSH read failed ({n})."); }
                    if (pending == null && input.TryDequeue(out pending)) { pendingPin = GCHandle.Alloc(pending,GCHandleType.Pinned); offset = 0; progress.Restart(); }
                    if (pending != null)
                    {
                        nint n = SSHNative.Write(channel,pendingPin.AddrOfPinnedObject()+offset,(nuint)(pending.Length-offset));
                        if (n > 0) { offset += (int)n; progress.Restart(); changed = true; if (offset == pending.Length) { Interlocked.Add(ref inputSize,-pending.Length); CryptographicOperations.ZeroMemory(pending); pendingPin.Free(); pending = null; } }
                        else if (n != SSHNative.Again && n < 0) throw new IOException($"SSH write failed ({n}).");
                        if (pending != null && progress.Elapsed > TimeSpan.FromSeconds(20)) throw new TimeoutException("SSH input stalled.");
                    }
                    long requested = Interlocked.Read(ref requestedSize); if (resizing == 0 && requested != resized) resizing = requested;
                    if (resizing != 0) { int rc = SSHNative.Resize(channel,(int)(resizing>>32),(int)resizing); if (rc == 0) { resized = resizing; resizing = 0; } else if (rc != SSHNative.Again) throw new IOException($"SSH resize failed ({rc})."); }
                    if(!full && pending==null && resizing==0)
                    {
                        long now=Stopwatch.GetTimestamp();
                        if(Stopwatch.GetElapsedTime(aliveAt,now)>TimeSpan.FromMilliseconds(250)) { foreach(var peer in peers) { int rc=SSHNative.Alive(peer.Session); if(rc!=0) throw new IOException($"SSH keepalive failed ({rc})."); } aliveAt=now; }
                        if(peers.Any(peer=>Stopwatch.GetElapsedTime(peer.ReceivedAt,now)>receiveTimeout)) throw new TimeoutException("SSH server stopped responding to keepalives.");
                    }
                    changed = PumpSFTP() || changed;
                    if (SSHNative.Eof(channel) != 0 && !changed) { ExitCode = SSHNative.Exit(channel); Status = "Exited: " + ExitCode; break; }
                    if (!changed) Thread.Sleep(10);
                }
            }
            finally { bufferPin.Free(); if (pendingPin.IsAllocated) pendingPin.Free(); if (pending != null) CryptographicOperations.ZeroMemory(pending); }
            if (cancel.IsCancellationRequested) throw new OperationCanceledException(cancel.Token);
        }
        catch (OperationCanceledException) { Status = "Cancelled"; ready.TrySetCanceled(); }
        catch (Exception) when(cancel.IsCancellationRequested) { Status="Cancelled"; ready.TrySetCanceled(); }
        catch (Exception ex) { Failure=ex;Status = ex.Message; ready.TrySetException(ex); }
        finally
        {
            RemoteDirectory.Close();try { cancel.Cancel(); } catch(AggregateException) { }
            socket?.Dispose(); CloseSFTP(); for (int i=peers.Count-1;i>=0;i--) { int rc = SSHNative.Free(peers[i].Session); if(rc != 0) Status = $"SSH cleanup failed ({rc})."; GC.KeepAlive(peers[i]); } peers.Clear(); ReleasePins();
            while (input.TryDequeue(out var bytes)) CryptographicOperations.ZeroMemory(bytes); Interlocked.Exchange(ref inputSize,0); running=false; cancel.Dispose();
        }
    }
    public void Dispose() { if (Interlocked.Exchange(ref disposed,1) != 0) return; RemoteDirectory.Close();try { cancel.Cancel(); } catch (ObjectDisposedException) { } catch(AggregateException) { } socket?.Dispose(); }
}
