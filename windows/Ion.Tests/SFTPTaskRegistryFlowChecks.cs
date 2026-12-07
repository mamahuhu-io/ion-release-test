using Ion.Platform;

static class SFTPTaskRegistryFlowChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Use a fresh isolated directory.");Directory.CreateDirectory(root);
        int checks=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;Console.WriteLine("PASS UX2a flow "+label);}
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-fixture",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready;
        await using var registry=new SFTPTaskRegistry();var queue=registry.GetQueue(session,root);string prefix="ux2-"+Guid.NewGuid().ToString("N");
        var pairs=Enumerable.Range(0,12).Select(i=>new SFTPBatchSelection(Path.Combine(root,prefix+" 中文 "+i+".txt"),"/uploads/"+prefix+" 中文 "+i+".txt")).ToArray();foreach(var pair in pairs)File.WriteAllText(pair.LocalPath,"PUBLIC "+pair.RemotePath);
        var plan=await session.PlanBatchAsync(true,pairs);var sent=await queue.EnqueueBatchAsync(plan,SFTPConflictChoice.Stop,"PUBLIC batch");var snapshot=registry.Snapshot();
        Check(sent.Completed==12&&snapshot.Batches.Single().Batch is {Total:12,Completed:12,Phase:"Completed"},"live batch exposes completed counts and stable identity");
        Check(snapshot.Batches.Single().Batch is {Upload:true} info&&info.TotalBytes==plan.Bytes&&info.Destinations.Contains(pairs[0].RemotePath),"batch exposes planned direction byte total and real destination metadata");
        var batchId=snapshot.Batches.Single().Batch.Id;Check(snapshot.Tasks.Length==12&&snapshot.Tasks.All(t=>t.BatchId==batchId&&t.Upload&&t.LocalPath.Length>0&&t.RemotePath.Length>0),"every file carries actual paths direction and parent batch");
        Check(snapshot.Tasks.All(t=>t.Progress.Phase=="Completed"),"success uses verified terminal transfer phase");
        var conflicts=await session.PlanBatchAsync(true,pairs);await queue.EnqueueBatchAsync(conflicts,SFTPConflictChoice.Skip,"PUBLIC skipped");Check(registry.Snapshot().Batches.Last().Batch.Skipped==12,"skipped files counted without invented transfer rows");
        await queue.EnqueueBatchAsync(conflicts,SFTPConflictChoice.KeepBoth,"PUBLIC copies");Check(registry.Snapshot().Tasks.Count(t=>t.RemotePath.Contains(".ion-copy-"))==12,"keep both reports actual generated destination paths");
        string downloaded=Path.Combine(root,"PUBLIC downloaded 中文.txt");await queue.EnqueueSelectionsAsync(false,[new(downloaded,pairs[0].RemotePath)],"PUBLIC download metadata");var downloadBatch=registry.Snapshot().Batches.Last().Batch;
        Check(!downloadBatch.Upload&&downloadBatch.TotalBytes==new FileInfo(pairs[0].LocalPath).Length&&downloadBatch.Destinations==SFTPEntry.DisplayText(downloaded)&&File.ReadAllBytes(downloaded).SequenceEqual(File.ReadAllBytes(pairs[0].LocalPath)),"deferred download planning publishes local destination and correct byte total with identical file contents");
        var failed=await session.PlanBatchAsync(true,pairs);try{await queue.EnqueueBatchAsync(failed,SFTPConflictChoice.Stop,"PUBLIC rejected");throw new Exception("Stop unexpectedly succeeded");}catch(IOException){}
        Check(registry.Snapshot().Batches.Last().Batch is {Phase:"Failed",Error:not null},"pre-transfer batch rejection is visible without a native file task");
        string large=Path.Combine(root,"large.bin");File.WriteAllBytes(large,new byte[4*1024*1024]);var cancellable=await session.PlanBatchAsync(true,[new(large,"/uploads/"+prefix+"-cancel")]);var work=queue.EnqueueBatchAsync(cancellable,SFTPConflictChoice.Stop,"PUBLIC cancel");var cancelId=registry.Snapshot().Batches.Last().Batch.Id;
        Check(registry.CancelBatch(cancelId),"registry cancellation targets the accepted batch");try{await work;throw new Exception("Cancellation ignored");}catch(OperationCanceledException){}
        Check(registry.Snapshot().Batches.Last().Batch.Phase=="Cancelled"&&!registry.Busy,"cancelled batch drains and stops remaining work");
        var id=registry.ConnectionId(session);await registry.RetireAsync(session);snapshot=registry.Snapshot();Check(snapshot.Connections.Single(c=>c.Id==id).Connected==false&&snapshot.Tasks.Length>=24,"retirement retains file and batch history after draining");
        Check(!registry.Sessions.Any()&&session.Running,"retirement releases registry network references without disconnecting SSH itself");session.Dispose();await session.Completion;
        Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"native resources released");Console.WriteLine($"PASS UX2a flow {checks} checks");
    }
}
