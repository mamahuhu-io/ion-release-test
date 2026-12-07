namespace Ion.Platform.SSHBridge;

public sealed record SSHBridgeTarget(string Source,string Alias)
{
    public string[]? Arguments {get;init;}
    internal SSHBridgeTarget? Resolved {get;set;}
    public void Validate()
    {
        // Source is part of the identity, never inferred from a matching alias.
        if(Source is not ("vault" or "openssh" or "auto") || string.IsNullOrWhiteSpace(Alias) || Alias.Length>256 || Alias.Any(char.IsControl))
            throw new InvalidDataException("Unsupported SSH bridge target.");
        if(Source=="auto"&&(Arguments is not{Length:1}||Arguments[0]!=Alias))throw new InvalidDataException("Invalid automatic alias request.");
        if(Source=="vault" ? Arguments!=null : Arguments is not {Length: >0 and <=24} || Arguments.Any(a=>a==null || a.Length>1024 || a.Any(char.IsControl)) || Arguments.Sum(a=>a.Length)>3000)
            throw new InvalidDataException("Invalid SSH bridge arguments.");
    }
}
public sealed record RemoteFileBinding(Guid PaneId,Guid InvocationId,SSHBridgeTarget Target,SSHSession Session);

/// <summary>Remote file context only; never changes the local terminal transport.</summary>
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class RemoteFileContext : IDisposable
{
    readonly object gate=new();
    RemoteFileLease? active;
    bool disposed;
    public Guid PaneId {get;}=Guid.NewGuid();
    public event Action? Changed;
    public RemoteFileBinding? Current {get{lock(gate)return active?.Binding;}}
    public void Disconnect(SSHSession? expected=null)
    {
        RemoteFileLease? lease;lock(gate)lease=expected==null || ReferenceEquals(active?.Binding?.Session,expected)?active:null;
        lease?.Dispose();
    }
    internal RemoteFileLease Reserve(Guid invocation,SSHBridgeTarget target)
    {
        target.Validate();
        lock(gate)
        {
            ObjectDisposedException.ThrowIf(disposed,this);
            if(active!=null)throw new InvalidOperationException("Pane already has an SSH bridge invocation.");
            return active=new(this,invocation,target);
        }
    }
    internal bool Attach(RemoteFileLease lease,SSHSession session)
    {
        lock(gate)
        {
            if(disposed || active!=lease || lease.Token.IsCancellationRequested)return false;
            if(lease.Target.Source=="auto"&&lease.Target.Resolved?.Source is not("vault" or "openssh"))return false;
            lease.Binding=new(PaneId,lease.Invocation,lease.Target.Resolved??lease.Target,session);
        }
        Notify();return true;
    }
    internal void Release(RemoteFileLease lease)
    {
        SSHSession? session;
        lock(gate){if(active!=lease)return;session=lease.Binding?.Session;lease.Binding=null;active=null;}
        session?.Dispose();
        Notify();
    }
    void Notify()
    {
        // Notifications run on the broker thread. UI subscribers must dispatch.
        // A failed observer must not retain a remote session or block cleanup.
        foreach(Action observer in Changed?.GetInvocationList()??[])try{observer();}catch{}
    }
    public void Dispose()
    {
        RemoteFileLease? lease;
        lock(gate){if(disposed)return;disposed=true;lease=active;}
        lease?.Dispose();
    }
}
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal sealed class RemoteFileLease(RemoteFileContext owner,Guid invocation,SSHBridgeTarget target) : IDisposable
{
    readonly CancellationTokenSource stop=new();
    int disposed;
    public Guid Invocation {get;}=invocation;
    public SSHBridgeTarget Target {get;}=target;
    public CancellationToken Token=>stop.Token;
    public RemoteFileBinding? Binding {get;set;}
    public void Dispose()
    {
        if(Interlocked.Exchange(ref disposed,1)!=0)return;
        stop.Cancel();owner.Release(this);
        // Token remains readable by asynchronous teardown until it completes.
    }
}
