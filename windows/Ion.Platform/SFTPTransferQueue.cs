namespace Ion.Platform;

// A session owns accepted work; visibility and view instances do not own cancellation.
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public sealed class SFTPTransferQueue : IAsyncDisposable
{
    readonly SSHSession session;
    readonly string journals;
    readonly object gate=new();
    readonly CancellationTokenSource lifetime=new();
    readonly List<(SFTPTransfer Transfer,string Label)> history=[];
    readonly List<Task> work=[];
    readonly SemaphoreSlim batchSerial=new(1,1);
    readonly Dictionary<Guid,CancellationTokenSource> batches=[];
    readonly Action<SFTPTransfer,string,Guid?>? tracked;
    readonly Action<SFTPBatchSnapshot>? batchChanged;
    public int PendingBatches {get{lock(gate)return batches.Count;}}
    readonly Dictionary<string,long> changedDirectories=new(StringComparer.Ordinal);
    long directoryVersion;
    public long DirectoryVersion(string path){lock(gate)return changedDirectories.GetValueOrDefault(path);}
    void MarkDirectory(string path){lock(gate){changedDirectories[path]=++directoryVersion;if(changedDirectories.Count>256)changedDirectories.Remove(changedDirectories.Keys.First());}}
    readonly Dictionary<Guid,(SFTPConflict Conflict,TaskCompletionSource<SFTPConflictAnswer> Answer)> conflicts=[];
    public SFTPConflict[] Conflicts {get{lock(gate)return conflicts.Values.Where(c=>!c.Answer.Task.IsCompleted).Select(c=>c.Conflict).ToArray();}}
    public bool ResolveConflict(Guid id,SFTPConflictAnswer answer){if(answer.Choice is not (SFTPConflictChoice.Skip or SFTPConflictChoice.KeepBoth or SFTPConflictChoice.Replace))return false;lock(gate)return conflicts.TryGetValue(id,out var pending)&&pending.Answer.TrySetResult(answer);}
    bool stopped;
    Task? stop;
    public SFTPTransferQueue(SSHSession session,string journals,Action<SFTPTransfer,string,Guid?>? tracked=null,Action<SFTPBatchSnapshot>? batchChanged=null){this.session=session;this.journals=journals;this.tracked=tracked;this.batchChanged=batchChanged;}
    public CancellationToken Token=>lifetime.Token;
    public (SFTPTransfer Transfer,string Label)[] Snapshot {get{lock(gate)return history.ToArray();}}
    public bool Busy {get{lock(gate)return work.Any(t=>!t.IsCompleted) || history.Any(t=>!t.Transfer.Result.IsCompleted);}}
    public Task RunAsync(Func<CancellationToken,Task> operation)
    {
        lock(gate)
        {
            ObjectDisposedException.ThrowIf(stopped,this);
            work.RemoveAll(t=>t.IsCompleted);
            var task=operation(lifetime.Token);work.Add(task);return task;
        }
    }
    public void Track(SFTPTransfer transfer,string label,Guid? batchId=null)
    {
        lock(gate)
        {
            if(stopped)transfer.Cancel();
            while(history.Count>=32 && history.FindIndex(t=>t.Transfer.Result.IsCompleted) is int index && index>=0)history.RemoveAt(index);
            history.Add((transfer,label));tracked?.Invoke(transfer,label,batchId);
            if(transfer.Upload)_=ObserveChange();
            async Task ObserveChange(){try{await transfer.Result.ConfigureAwait(false);MarkDirectory(SFTPPath.Parent(transfer.RemotePath));}catch{}}
        }
    }
    public Task EnqueueAsync(bool upload,string local,string remote,string label)=>RunAsync(async token=>Track(await session.TransferFileAsync(upload,local,remote,journals,token).ConfigureAwait(false),label));
    public async Task<SFTPTransfer> RecoverAsync(string record,string label)
    {
        SFTPTransfer? transfer=null;await RunAsync(async token=>{transfer=await session.RecoverTransferAsync(record,journals,token).ConfigureAwait(false);Track(transfer,label);}).ConfigureAwait(false);return transfer!;
    }
    public Task<SFTPBatchResult> EnqueueBatchAsync(SFTPBatchPlan plan,SFTPConflictChoice choice,string label,IProgress<SFTPBatchProgress>? progress=null)
        =>EnqueuePlan(plan,label,progress,(report,observe,resolve,token)=>session.ExecuteBatchAsync(plan,choice,journals,report,observe,token,resolve));
    public Task<SFTPBatchResult> EnqueueSyncAsync(SFTPSyncPlan plan,SFTPConflictChoice choice,string label,IProgress<SFTPBatchProgress>? progress=null,bool deletionConfirmed=false)
        =>EnqueuePlan(plan.Batch,label,progress,async(report,observe,resolve,token)=>
        {
            try{return await session.ExecuteSyncAsync(plan,choice,journals,report,observe,token,deletionConfirmed).ConfigureAwait(false);}
            finally{if(plan.Upload){MarkDirectory(plan.Remote);foreach(var item in plan.Deletions)MarkDirectory(SFTPPath.Parent(item.RemotePath));}}
        });
    Task<SFTPBatchResult> EnqueuePlan(SFTPBatchPlan plan,string label,IProgress<SFTPBatchProgress>? progress,Func<IProgress<SFTPBatchProgress>,Action<SFTPTransfer>,Func<SFTPBatchItem,CancellationToken,Task<SFTPConflictChoice>>,CancellationToken,Task<SFTPBatchResult>> execute,Func<CancellationToken,Task<SFTPBatchPlan>>? prepare=null)
    {
        lock(gate)
        {
            ObjectDisposedException.ThrowIf(stopped,this);
            if(batches.Count>=8)throw new InvalidOperationException("Eight batches are already pending; wait for one to finish.");
            var cancellation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);var id=Guid.NewGuid();batches.Add(id,cancellation);
            var directories=plan.Items.Where(i=>i.Directory).Select(i=>i.LocalPath).ToHashSet(StringComparer.OrdinalIgnoreCase);
            string paths=string.Join("\n",plan.Items.Where(i=>!directories.Contains(Path.GetDirectoryName(i.LocalPath)??"")).Select(i=>SFTPEntry.DisplayText(i.LocalPath)+" ↔ "+SFTPEntry.DisplayText(i.RemotePath)));
            var state=new SFTPBatchSnapshot(id,label,"Queued",plan.Items.Count(i=>!i.Directory)+plan.AdditionalOperations,0,0,null,DateTimeOffset.UtcNow,paths,plan.Upload,prepare==null?plan.Bytes:null,Destinations(plan));batchChanged?.Invoke(state);
            void Publish(string phase,string? error=null){state=state with{Phase=phase,Error=error};batchChanged?.Invoke(state);}
            var observed=new SFTPInlineProgress(p=>{state=state with{Completed=p.Completed,Skipped=p.Skipped};Publish("Transferring");progress?.Report(p);});
            var task=Execute();work.RemoveAll(t=>t.IsCompleted);work.Add(task);return task;
            async Task<SFTPBatchResult> Execute()
            {
                bool entered=false;int acceptedIndex=0;
                try
                {
                    await batchSerial.WaitAsync(cancellation.Token).ConfigureAwait(false);entered=true;Publish("Preparing");
                    if(prepare!=null){plan=await prepare(cancellation.Token).ConfigureAwait(false);state=state with{Total=plan.Items.Count(i=>!i.Directory),TotalBytes=plan.Bytes,Destinations=Destinations(plan),Paths=string.Join("\n",plan.Items.Take(128).Select(i=>SFTPEntry.DisplayText(i.LocalPath)+" ↔ "+SFTPEntry.DisplayText(i.RemotePath)))};Publish("Preparing");}
                    SFTPConflictChoice? remaining=null;
                    async Task<SFTPConflictChoice> Resolve(SFTPBatchItem item,CancellationToken token)
                    {
                        if(remaining is {} policy)return policy;
                        var destination=await session.DestinationAsync(plan.Upload,item.LocalPath,item.RemotePath,token).ConfigureAwait(false)??throw new IOException("Destination changed; submit the file again.");
                        var conflict=new SFTPConflict(Guid.NewGuid(),id,plan.Upload,item.LocalPath,item.RemotePath,destination);var answer=new TaskCompletionSource<SFTPConflictAnswer>(TaskCreationOptions.RunContinuationsAsynchronously);
                        lock(gate)conflicts.Add(conflict.Id,(conflict,answer));Publish("WaitingForDecision");
                        try{var decision=await answer.Task.WaitAsync(token).ConfigureAwait(false);if(decision.ApplyToBatch)remaining=decision.Choice;return decision.Choice;}finally{lock(gate)conflicts.Remove(conflict.Id);Publish("Transferring");}
                    }
                    var result=await execute(observed,t=>Track(t,label+" · "+(++acceptedIndex),id),Resolve,cancellation.Token).ConfigureAwait(false);
                    if(plan.Upload)foreach(var directory in plan.Items.Where(i=>i.Directory))MarkDirectory(SFTPPath.Parent(directory.RemotePath));
                    state=state with{Completed=result.Completed,Skipped=result.Skipped};Publish("Completed");return result;
                }
                catch(OperationCanceledException){Publish("Cancelled");throw;}
                catch(Exception ex){Publish("Failed",ex.Message);throw;}
                finally
                {
                    if(entered)batchSerial.Release();
                    lock(gate)batches.Remove(id);cancellation.Dispose();
                }
            }
        }
    }
    public Task<SFTPBatchResult> EnqueueSelectionsAsync(bool upload,IReadOnlyList<SFTPBatchSelection> selections,string label)
    {
        var captured=selections.ToArray();SFTPBatchPlan? prepared=null;
        return EnqueuePlan(new(upload,"",[]),label,null,(report,observe,resolve,token)=>session.ExecuteBatchAsync(prepared!,SFTPConflictChoice.Ask,journals,report,observe,token,resolve),async token=>prepared=await session.PlanBatchAsync(upload,captured,token).ConfigureAwait(false));
    }
    static string Destinations(SFTPBatchPlan plan)
    {
        var directories=plan.Items.Where(i=>i.Directory).Select(i=>i.LocalPath).ToHashSet(StringComparer.OrdinalIgnoreCase);
        return string.Join("; ",plan.Items.Where(i=>!directories.Contains(Path.GetDirectoryName(i.LocalPath)??"")).Select(i=>SFTPEntry.DisplayText(plan.Upload?i.RemotePath:i.LocalPath)).Distinct());
    }
    public void CancelBatch(Guid id){lock(gate)if(batches.TryGetValue(id,out var batch))batch.Cancel();}
    sealed class SFTPInlineProgress(Action<SFTPBatchProgress> report):IProgress<SFTPBatchProgress>{public void Report(SFTPBatchProgress value)=>report(value);}
    public void CancelAll(){lock(gate){foreach(var batch in batches.Values.ToArray())batch.Cancel();foreach(var item in history)item.Transfer.Cancel();}}
    public ValueTask DisposeAsync()
    {
        lock(gate)
        {
            if(stop!=null)return new(stop);
            stopped=true;lifetime.Cancel();foreach(var item in history)item.Transfer.Cancel();
            stop=DrainAsync(work.ToArray());return new(stop);
        }
    }
    async Task DrainAsync(Task[] accepted)
    {
        foreach(var task in accepted)try{await task.ConfigureAwait(false);}catch{ }
        // Submissions/batches can publish a final transfer while cancellation is draining.
        foreach(var item in Snapshot)try{await item.Transfer.Result.ConfigureAwait(false);}catch{ }
        batchSerial.Dispose();lifetime.Dispose();
    }
}
