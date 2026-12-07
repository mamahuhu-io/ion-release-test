using Ion.Platform;

static class SFTPTaskRegistryChecks
{
    public static async Task Run()
    {
        int checks=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;Console.WriteLine("PASS UX2a "+label);}
        static SSHSession Session(string alias){using var c=new CancellationTokenSource();c.Cancel();return new([new SSHHost{Connection=new(){Alias=alias,Hostname="127.0.0.1",Port=1,User="fixture"}}],(_,_)=>throw new Exception("No authentication"),(_,_)=>throw new Exception("No authentication"),c.Token);}
        static SFTPTransfer Transfer(string phase,bool ended=true)
        {var t=new SFTPTransfer(CancellationToken.None,true,@"F:\public\source.txt","/public/target.txt");t.Update(t.Progress with{Phase=phase,Bytes=1024,Total=1024,JournalPath=phase=="OutcomeUnknown"?@"F:\public\journal.json":null});if(ended){t.Completion.TrySetResult(t.Progress);t.End();}else t.Token.Register(()=>{t.Update(t.Progress with{Phase="Cancelled"});t.Completion.TrySetCanceled();});return t;}
        using var first=Session("same-alias");using var second=Session("same-alias");
        await using var registry=new SFTPTaskRegistry();var q=registry.GetQueue(first,@"F:\public");var other=registry.GetQueue(second,@"F:\public");
        Check(ReferenceEquals(q,registry.GetQueue(first,@"F:\public")),"application reuses one queue per concrete session");
        Guid a=registry.ConnectionId(first)!.Value,b=registry.ConnectionId(second)!.Value;Check(a!=b,"equal aliases retain distinct session identities");
        var active=Transfer("Transferring",false);q.Track(active,"active");
        for(int i=0;i<600;i++)q.Track(Transfer("Completed"),"file "+i);
        other.Track(Transfer("Completed"),"other");
        var snapshot=registry.Snapshot();Check(snapshot.Tasks.Count(t=>!t.Active)==SFTPTaskRegistry.HistoryLimit&&snapshot.Tasks.Any(t=>t.Id==active.Progress.Id),"terminal history bounded without evicting active work");
        Check(snapshot.Tasks.Length>q.Snapshot.Length&&snapshot.Evicted>0,"registry history independent of 32-item view queue history");
        var unknown=Transfer("OutcomeUnknown");q.Track(unknown,"uncertain");registry.ClearCompleted(a);snapshot=registry.Snapshot();
        Check(snapshot.Tasks.Any(t=>t.Id==unknown.Progress.Id)&&snapshot.Tasks.Any(t=>t.Id==active.Progress.Id),"clear completed preserves active and uncertain outcomes");
        Check(snapshot.Tasks.Any(t=>t.ConnectionId==b),"scope clear does not erase another connection");
        Check(registry.CancelTask(active.Progress.Id)&&!registry.CancelTask(active.Progress.Id)&&active.Token.IsCancellationRequested,"cancel is idempotent and reaches owned transfer");
        active.Update(active.Progress with{Phase="Cancelled"});active.Completion.TrySetCanceled();active.End();
        await registry.RetireAsync(first);snapshot=registry.Snapshot();
        Check(!registry.Sessions.Contains(first)&&snapshot.Connections.Single(c=>c.Id==a).Connected==false&&snapshot.Tasks.Any(t=>t.Id==unknown.Progress.Id),"retired connection releases queue ownership and retains value history");
        Check(!registry.CancelTask(unknown.Progress.Id)&&!registry.CancelBatch(Guid.NewGuid()),"ended or missing work cannot be cancelled");
        first.Dispose();second.Dispose();await first.Completion;await second.Completion;
        Check(SSHSession.ActiveNativeSessions==0,"synthetic registry checks never retain native sessions");
        Console.WriteLine($"PASS UX2a {checks} registry checks");
    }
}
