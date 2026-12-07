using Ion.Platform;

static class SFTPFileSelectionChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Use a fresh isolated directory.");Directory.CreateDirectory(root);
        int checks=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS UX1b "+name);}
        void Reject(Action action,string name){try{action();}catch(Exception e)when(e is InvalidDataException or InvalidOperationException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
        async Task RejectAsync(Func<Task> action,string name){try{await action();}catch(Exception e)when(e is IOException or InvalidDataException or OperationCanceledException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
        static SFTPEntry Entry(string name,uint? mode=0x8000)=>new(name,1,null,mode);
        string remote="/uploads/ux1b-"+Guid.NewGuid().ToString("N");
        string source=Path.Combine(root,"source"),destination=Path.Combine(root,"download");Directory.CreateDirectory(source);Directory.CreateDirectory(destination);
        string[] paths=Enumerable.Range(0,12).Select(i=>Path.Combine(source,$"中文 空格 {i}.txt")).ToArray();
        foreach(string path in paths)File.WriteAllText(path,"PUBLIC UX1b "+Path.GetFileName(path));
        var mutable=paths.ToList();var selection=SFTPFileSelection.ForUpload(remote,mutable);mutable.Clear();
        Check(selection.Pairs.Length==12&&selection.Pairs[0].RemotePath==remote+"/中文 空格 0.txt","snapshot preserves Unicode and spaces independently of caller collection");
        Reject(()=>SFTPFileSelection.ForUpload(remote,[]),"empty selection rejected");
        Reject(()=>SFTPFileSelection.ForUpload(remote,Enumerable.Repeat(paths[0],65)),"65 files rejected");
        Reject(()=>SFTPFileSelection.ForUpload(remote,[source]),"directory upload rejected");
        Reject(()=>SFTPFileSelection.ForUpload(remote,[paths[0],paths[0]]),"duplicate upload destinations rejected");
        foreach(string unsafeName in new[]{"../escape","..\\escape","F:escape","CON","a.","a ","a:b","a/b","a\\b"})
            Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry(unsafeName)],destination),"unsafe local name rejected: "+unsafeName);
        Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry("a"),Entry("A")],destination),"case-folded collision rejected");
        Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry("é"),Entry("e\u0301")],destination),"Unicode-normalized collision rejected");
        Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry("folder",0x4000)],destination),"download directory rejected");
        Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry("link",0xa000)],destination),"download symbolic link rejected");
        Reject(()=>SFTPFileSelection.ForDownload(remote,[Entry("unknown",null)],destination),"unknown file type rejected");
        var single=SFTPFileSelection.ForDownload(remote,[Entry("original")],destination).WithDownloadName("另存 空格.txt");
        Check(single.Pairs[0].LocalPath==Path.Combine(destination,"另存 空格.txt")&&single.Pairs[0].RemotePath==remote+"/original","single save name changes only local leaf");
        Reject(()=>single.WithDownloadName("..\\escape"),"save name cannot escape folder");
        Reject(()=>single.WithDownloadName("NUL.txt"),"reserved save name rejected");
        Reject(()=>selection.WithDownloadName("name"),"upload cannot rename through download control");
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
        await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));
        string empty=Path.Combine(root,"empty");Directory.CreateDirectory(empty);
        await session.ExecuteBatchAsync(await session.PlanBatchAsync(true,[new(empty,remote)]),SFTPConflictChoice.Stop,root);
        string journals=Path.Combine(root,"journals");Directory.CreateDirectory(journals);
        await using(var queue=new SFTPTransferQueue(session,journals))
        {
            var plan=await session.PlanBatchAsync(true,selection.Pairs);selection.ValidatePlan(plan);
            Check(plan.Items.Length==12&&plan.Conflicts==0&&queue.Snapshot.Length==0,"preflight maps all files without submitting transfers");
            var sent=await queue.EnqueueBatchAsync(plan,SFTPConflictChoice.Stop,"12 selected files").WaitAsync(TimeSpan.FromMinutes(2));
            Check(sent.Completed==12&&queue.Snapshot.Length==12&&queue.Snapshot.All(t=>t.Transfer.Result.IsCompletedSuccessfully),"more than native queue capacity transfers sequentially");
            Check(queue.Snapshot.Select(t=>t.Label).Distinct().Count()==12,"each accepted file has distinct task label");
            var download=SFTPFileSelection.ForDownload(remote,paths.Select(p=>Entry(Path.GetFileName(p))),destination);
            var downPlan=await session.PlanBatchAsync(false,download.Pairs);download.ValidatePlan(downPlan);
            Check((await queue.EnqueueBatchAsync(downPlan,SFTPConflictChoice.Stop,"download")).Completed==12&&paths.All(p=>File.ReadAllBytes(p).SequenceEqual(File.ReadAllBytes(Path.Combine(destination,Path.GetFileName(p))))),"multi-file Unicode download roundtrip preserves content");
            var conflict=await session.PlanBatchAsync(false,download.Pairs);
            await RejectAsync(async()=>await queue.EnqueueBatchAsync(conflict,SFTPConflictChoice.Stop,"stop"),"conflicting Stop submits no overwrite");
            Check((await queue.EnqueueBatchAsync(conflict,SFTPConflictChoice.Skip,"skip")).Skipped==12,"Skip preserves all existing targets");
            Check((await queue.EnqueueBatchAsync(conflict,SFTPConflictChoice.KeepBoth,"copy")).Completed==12&&Directory.GetFiles(destination,"*.ion-copy-*").Length==12,"Keep both creates distinct copies");
            string changed=Path.Combine(source,"changed.txt");File.WriteAllText(changed,"PUBLIC BEFORE");var changeSelection=SFTPFileSelection.ForUpload(remote,[changed]);var changePlan=await session.PlanBatchAsync(true,changeSelection.Pairs);File.AppendAllText(changed," AFTER");
            await RejectAsync(async()=>await queue.EnqueueBatchAsync(changePlan,SFTPConflictChoice.Stop,"changed"),"source changed after preview rejected");
            Check(!(await session.ListDirectoryAsync(remote)).Entries.Any(e=>e.Name=="changed.txt"),"changed source rejected before destination write");
            string switched=Path.Combine(source,"switched");File.WriteAllText(switched,"PUBLIC");var switchSelection=SFTPFileSelection.ForUpload(remote,[switched]);File.Delete(switched);Directory.CreateDirectory(switched);var recursive=await session.PlanBatchAsync(true,switchSelection.Pairs);
            Reject(()=>switchSelection.ValidatePlan(recursive),"file replaced by directory cannot introduce recursive work");
            // Cancellation from the first accepted transfer must prevent every later file and queued batch.
            string cancelA=Path.Combine(source,"cancel-a.bin"),cancelB=Path.Combine(source,"cancel-b.txt");File.WriteAllBytes(cancelA,new byte[4*1024*1024]);File.WriteAllText(cancelB,"PUBLIC NEVER SENT");
            var cancelSelection=SFTPFileSelection.ForUpload(remote,[cancelA,cancelB]);var cancelPlan=await session.PlanBatchAsync(true,cancelSelection.Pairs);
            var queuedSelection=SFTPFileSelection.ForUpload(remote,[cancelB]);var queuedPlan=await session.PlanBatchAsync(true,queuedSelection.Pairs);
            var cancelWork=queue.EnqueueBatchAsync(cancelPlan,SFTPConflictChoice.Stop,"cancel");
            var queuedWork=queue.EnqueueBatchAsync(queuedPlan,SFTPConflictChoice.Stop,"queued cancellation");
            var until=DateTime.UtcNow.AddSeconds(20);while(!queue.Snapshot.Any(t=>t.Label.StartsWith("cancel ·"))&&!cancelWork.IsCompleted&&DateTime.UtcNow<until)await Task.Delay(1);
            queue.CancelAll();await RejectAsync(async()=>await cancelWork,"batch cancellation reaches active work");
            await RejectAsync(async()=>await queuedWork,"batch cancellation reaches waiting batches");
            Check(!(await session.ListDirectoryAsync(remote)).Entries.Any(e=>e.Name=="cancel-b.txt"),"batch cancellation prevents remaining file submission");
            Check(queue.PendingBatches==0,"batch registrations drained after success failure and cancellation");
        }
        session.Dispose();await session.Completion;
        Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"native resources released");
        Console.WriteLine($"PASS UX1b {checks} checks");
    }
}
