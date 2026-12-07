using System.Runtime.Versioning;

namespace Ion.Platform;

public sealed record SFTPBatchSnapshot(Guid Id,string Label,string Phase,int Total,int Completed,int Skipped,string? Error,DateTimeOffset Created,string Paths="",bool Upload=false,long? TotalBytes=null,string Destinations="");
public sealed record SFTPConnectionSnapshot(Guid Id,string Label,bool Connected);
public sealed record SFTPTaskSnapshot(Guid Id,Guid ConnectionId,Guid? BatchId,string Label,bool Upload,string LocalPath,string RemotePath,SFTPTransferProgress Progress,bool Cancelling,DateTimeOffset Created)
{
    public bool Active=>Progress.Phase is not ("Completed" or "Failed" or "Cancelled" or "OutcomeUnknown");
    public bool NeedsAttention=>Progress.Phase is "Failed" or "OutcomeUnknown" || Progress.JournalPath!=null&&Progress.Phase=="Cancelled";
}
public sealed record SFTPRegisteredBatch(Guid ConnectionId,SFTPBatchSnapshot Batch,bool Cancelling)
{
    public bool Active=>Batch.Phase is not ("Completed" or "Failed" or "Cancelled");
}
public sealed record SFTPRegistrySnapshot(SFTPConnectionSnapshot[] Connections,SFTPTaskSnapshot[] Tasks,SFTPRegisteredBatch[] Batches,long Evicted);

// Application-owned queues. Ended history contains value snapshots only, never SSH credentials/sessions.
[SupportedOSPlatform("windows")]
public sealed class SFTPTaskRegistry : IAsyncDisposable
{
    public const int HistoryLimit=512,BatchHistoryLimit=128;
    readonly object gate=new();
    sealed record Owner(Guid Id,string Label,SFTPTransferQueue Queue);
    sealed class Item(SFTPTaskSnapshot snapshot,SFTPTransfer transfer)
    {
        public SFTPTaskSnapshot Snapshot=snapshot;
        public SFTPTransfer? Transfer=transfer;
        public void Refresh(){if(Transfer is {} t){Snapshot=Snapshot with{Progress=t.Progress};if(t.Result.IsCompleted)Transfer=null;}}
    }
    readonly Dictionary<SSHSession,Owner> owners=[];
    readonly Dictionary<Guid,Item> tasks=[];
    readonly Dictionary<Guid,SFTPRegisteredBatch> batches=[];
    readonly Dictionary<Guid,string> labels=[];
    long evicted;
    bool disposed;
    public SSHSession[] Sessions {get{lock(gate)return owners.Keys.ToArray();}}
    public bool Busy {get{Owner[] current;lock(gate)current=owners.Values.ToArray();return current.Any(o=>o.Queue.Busy);}}
    public SFTPTransferQueue GetQueue(SSHSession session,string journals)
    {
        lock(gate)
        {
            ObjectDisposedException.ThrowIf(disposed,this);
            if(owners.TryGetValue(session,out var existing))return existing.Queue;
            var id=Guid.NewGuid();string label=session.FileEndpointLabel;labels[id]=label;
            var queue=new SFTPTransferQueue(session,journals,(transfer,title,batch)=>
            {
                lock(gate)
                {
                    var p=transfer.Progress;
                    tasks[p.Id]=new(new(p.Id,id,batch,title,transfer.Upload,transfer.LocalPath,transfer.RemotePath,p,false,DateTimeOffset.UtcNow),transfer);Prune();
                }
            },batch=>{lock(gate){bool cancelling=batches.TryGetValue(batch.Id,out var old)&&old.Cancelling;batches[batch.Id]=new(id,batch,cancelling);Prune();}});
            owners.Add(session,new(id,label,queue));return queue;
        }
    }
    public (Guid ConnectionId,string Label,SFTPConflict Conflict)[] Conflicts(Guid? scope=null)
    {
        Owner[] current;lock(gate)current=owners.Values.Where(o=>scope==null||o.Id==scope).ToArray();
        return current.SelectMany(o=>o.Queue.Conflicts.Select(c=>(o.Id,o.Label,c))).ToArray();
    }
    public bool ResolveConflict(Guid connection,Guid id,SFTPConflictAnswer answer)
    {Owner? owner;lock(gate)owner=owners.Values.SingleOrDefault(o=>o.Id==connection);return owner?.Queue.ResolveConflict(id,answer)==true;}
    public SSHSession? FindSession(Guid id){lock(gate)return owners.SingleOrDefault(p=>p.Value.Id==id).Key;}
    public Guid? ConnectionId(SSHSession session){lock(gate)return owners.TryGetValue(session,out var owner)?owner.Id:null;}
    public SFTPRegistrySnapshot Snapshot()
    {
        lock(gate)
        {
            Prune();var connected=owners.Values.Select(o=>o.Id).ToHashSet();
            var visible=connected.Concat(tasks.Values.Select(t=>t.Snapshot.ConnectionId)).Concat(batches.Values.Select(b=>b.ConnectionId)).ToHashSet();
            foreach(var id in labels.Keys.Where(id=>!visible.Contains(id)).ToArray())labels.Remove(id);
            return new(labels.Select(p=>new SFTPConnectionSnapshot(p.Key,p.Value,connected.Contains(p.Key))).ToArray(),tasks.Values.Select(t=>t.Snapshot).OrderBy(t=>t.Created).ToArray(),batches.Values.OrderBy(b=>b.Batch.Created).ToArray(),evicted);
        }
    }
    void Prune()
    {
        foreach(var item in tasks.Values)item.Refresh();
        var ended=tasks.Values.Where(t=>!t.Snapshot.Active).OrderBy(t=>t.Snapshot.NeedsAttention?1:0).ThenBy(t=>t.Snapshot.Created).ToArray();
        foreach(var item in ended.Take(Math.Max(0,ended.Length-HistoryLimit))){tasks.Remove(item.Snapshot.Id);evicted++;}
        var finished=batches.Values.Where(b=>!b.Active).OrderBy(b=>b.Batch.Phase=="Failed"?1:0).ThenBy(b=>b.Batch.Created).ToArray();
        foreach(var item in finished.Take(Math.Max(0,finished.Length-BatchHistoryLimit))){batches.Remove(item.Batch.Id);evicted++;}
    }
    public bool CancelTask(Guid id)
    {
        SFTPTransfer? transfer;
        lock(gate){if(!tasks.TryGetValue(id,out var item))return false;item.Refresh();if(!item.Snapshot.Active||item.Snapshot.Cancelling)return false;item.Snapshot=item.Snapshot with{Cancelling=true};transfer=item.Transfer;}
        transfer?.Cancel();return transfer!=null;
    }
    public bool CancelBatch(Guid id)
    {
        SFTPTransferQueue? queue;
        lock(gate){if(!batches.TryGetValue(id,out var batch)||!batch.Active||batch.Cancelling)return false;batches[id]=batch with{Cancelling=true};queue=owners.Values.SingleOrDefault(o=>o.Id==batch.ConnectionId)?.Queue;}
        queue?.CancelBatch(id);return queue!=null;
    }
    public void ClearCompleted(Guid? connectionId=null)
    {
        lock(gate)
        {
            Prune();foreach(var id in tasks.Where(p=>!p.Value.Snapshot.Active&&!p.Value.Snapshot.NeedsAttention&&(connectionId==null||p.Value.Snapshot.ConnectionId==connectionId)).Select(p=>p.Key).ToArray())tasks.Remove(id);
            foreach(var id in batches.Where(p=>!p.Value.Active&&(p.Value.Batch.Phase is "Completed" or "Cancelled")&&!tasks.Values.Any(t=>t.Snapshot.BatchId==p.Key&&t.Snapshot.NeedsAttention)&&(connectionId==null||p.Value.ConnectionId==connectionId)).Select(p=>p.Key).ToArray())batches.Remove(id);
        }
    }
    public async Task RetireAsync(SSHSession session)
    {
        Owner? owner;lock(gate)owners.TryGetValue(session,out owner);if(owner==null)return;
        await owner.Queue.DisposeAsync().ConfigureAwait(false);
        lock(gate){Prune();owners.Remove(session);}
    }
    public async ValueTask DisposeAsync()
    {
        SSHSession[] current;lock(gate){disposed=true;current=owners.Keys.ToArray();}
        foreach(var session in current)await RetireAsync(session).ConfigureAwait(false);
    }
}
