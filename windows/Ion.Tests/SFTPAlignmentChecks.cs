using Ion.Platform;
static class SFTPAlignmentChecks
{
    public static async Task Run(string data)
    {
        if(Directory.Exists(data))throw new IOException("Fresh isolated data required.");Directory.CreateDirectory(data);int count=0;void Check(bool ok,string label){if(!ok)throw new Exception(label);count++;Console.WriteLine("PASS alignment "+label);}
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-alignment",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
        try
        {
            await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));await using var registry=new SFTPTaskRegistry();var queue=registry.GetQueue(session,data);string file=Path.Combine(data,"中文 file.txt"),remote="/uploads/align-"+Guid.NewGuid().ToString("N");File.WriteAllText(file,"PUBLIC ORIGINAL");
            Check((await queue.EnqueueSelectionsAsync(true,[new(file,remote)],"Upload")).Completed==1,"ordinary submission scans and transfers without UI preview");
            Check(queue.DirectoryVersion("/uploads")>0,"completed upload marks affected directory for refresh");File.WriteAllText(file,"PUBLIC REPLACED CONTENT");
            async Task<SFTPConflict> Waiting(){var until=DateTime.UtcNow.AddSeconds(30);while(queue.Conflicts.Length==0&&DateTime.UtcNow<until)await Task.Delay(20);return queue.Conflicts.Single();}
            var replace=queue.EnqueueSelectionsAsync(true,[new(file,remote)],"Replace");var conflict=await Waiting();Check(!replace.IsCompleted&&registry.Snapshot().Batches.Any(b=>b.Batch.Phase=="WaitingForDecision"),"existing destination waits in application queue");
            Check((await session.PreviewTextAsync(remote)).Text=="PUBLIC ORIGINAL","waiting decision retains original target");
            registry.ResolveConflict(registry.ConnectionId(session)!.Value,conflict.Id,new(SFTPConflictChoice.Replace));Check((await replace).Completed==1&&(await session.PreviewTextAsync(remote)).Text=="PUBLIC REPLACED CONTENT","approved remote replacement commits verified contents atomically");
            var skip=queue.EnqueueSelectionsAsync(true,[new(file,remote)],"Skip");conflict=await Waiting();queue.ResolveConflict(conflict.Id,new(SFTPConflictChoice.Skip));Check((await skip).Skipped==1,"skip completes without altering target");
            var copies=queue.EnqueueSelectionsAsync(true,[new(file,remote)],"Keep both");conflict=await Waiting();queue.ResolveConflict(conflict.Id,new(SFTPConflictChoice.KeepBoth));Check((await copies).Completed==1,"keep both remains available in conflict queue");
            string local=Path.Combine(data,"download.txt");File.WriteAllText(local,"PUBLIC LOCAL ORIGINAL");var down=queue.EnqueueSelectionsAsync(false,[new(local,remote)],"Download replace");conflict=await Waiting();queue.ResolveConflict(conflict.Id,new(SFTPConflictChoice.Replace));Check((await down).Completed==1&&File.ReadAllText(local)=="PUBLIC REPLACED CONTENT","approved local replacement commits verified download");
            var stale=queue.EnqueueSelectionsAsync(false,[new(local,remote)],"Stale");conflict=await Waiting();File.WriteAllText(local,"PUBLIC USER CHANGE WHILE WAITING");queue.ResolveConflict(conflict.Id,new(SFTPConflictChoice.Replace));try{await stale;throw new Exception("Stale replacement accepted");}catch(IOException){}Check(File.ReadAllText(local)=="PUBLIC USER CHANGE WHILE WAITING","changed target invalidates stale replacement approval");
            var cancel=queue.EnqueueSelectionsAsync(true,[new(file,remote)],"Cancel");conflict=await Waiting();queue.CancelBatch(conflict.BatchId);try{await cancel;throw new Exception("Cancel ignored");}catch(OperationCanceledException){}Check(queue.Conflicts.Length==0&&!queue.Busy,"cancel waiting batch releases conflict and operation ownership");
            Check(!queue.ResolveConflict(conflict.Id,new(SFTPConflictChoice.Replace)),"ended decision cannot be reused");
            string folder="align-dir-"+Guid.NewGuid().ToString("N");await session.MakeDirectoryAsync("/uploads",folder);string dir="/uploads/"+folder;
            Check((await session.ListDirectoryAsync(dir)).Entries.Length==0,"create directory exposes an empty verified directory");
            var folderEntry=(await session.ListDirectoryAsync("/uploads")).Entries.Single(e=>e.Name==folder);await session.RenameEntryAsync("/uploads",folderEntry,folder+"-renamed");dir+="-renamed";
            Check((await session.ListDirectoryAsync(dir)).Path==dir,"rename directory preserves its contents and uses no-overwrite rename");
            await queue.EnqueueSelectionsAsync(true,[new(file,dir+"/file.txt")],"seed mutation");var member=(await session.ListDirectoryAsync(dir)).Entries.Single(e=>e.Name=="file.txt");
            await session.RenameEntryAsync(dir,member,"renamed.txt");Check((await session.PreviewTextAsync(dir+"/renamed.txt")).Text==File.ReadAllText(file),"rename regular file retains contents");
            var nonempty=(await session.ListDirectoryAsync("/uploads")).Entries.Single(e=>e.Name==folder+"-renamed");
            async Task Reject(Func<Task> action,string label){try{await action();throw new Exception("Unsafe operation accepted: "+label);}catch(Exception ex)when(ex is IOException or InvalidDataException){Check(true,label);}}
            await Reject(()=>session.DeleteEntryAsync("/uploads",nonempty),"nonempty directory delete fails without recursive removal");
            var renamed=(await session.ListDirectoryAsync(dir)).Entries.Single(e=>e.Name=="renamed.txt");
            await queue.EnqueueSelectionsAsync(true,[new(file,dir+"/existing.txt")],"existing");await Reject(()=>session.RenameEntryAsync(dir,renamed,"existing.txt"),"rename refuses an existing destination");
            await Reject(()=>session.MakeDirectoryAsync(dir,"../escape"),"new directory rejects traversal names");
            var link=(await session.ListDirectoryAsync("/")).Entries.Single(e=>e.Name=="preview-link");await Reject(()=>session.DeleteEntryAsync("/",link),"file management rejects symbolic links");
            File.WriteAllText(file,"PUBLIC MUTATED DIFFERENT LENGTH");var changed=await session.PlanBatchAsync(true,[new(file,dir+"/renamed.txt")]);await session.ExecuteBatchAsync(changed,SFTPConflictChoice.Replace,data);
            await Reject(()=>session.DeleteEntryAsync(dir,renamed),"stale selected metadata cannot delete a changed file");
            foreach(var item in (await session.ListDirectoryAsync(dir)).Entries)await session.DeleteEntryAsync(dir,item);
            var empty=(await session.ListDirectoryAsync("/uploads")).Entries.Single(e=>e.Name==folder+"-renamed");await session.DeleteEntryAsync("/uploads",empty);Check(!(await session.ListDirectoryAsync("/uploads")).Entries.Any(e=>e.Name==empty.Name),"delete regular files and empty directory removes only confirmed entries");
            string policyRoot="/uploads/policy-"+Guid.NewGuid().ToString("N");SFTPBatchSelection[] pair=[new(file,policyRoot+"-a"),new(file,policyRoot+"-b")];await queue.EnqueueSelectionsAsync(true,pair,"seed policy");var policyWork=queue.EnqueueSelectionsAsync(true,pair,"batch policy");var policyConflict=await Waiting();queue.ResolveConflict(policyConflict.Id,new(SFTPConflictChoice.Skip,true));Check((await policyWork).Skipped==2&&queue.Conflicts.Length==0,"apply-to-batch decision covers later conflicts only in the same batch");
            using(var noReplace=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-no-replace",Hostname="127.0.0.1",Port=22324,User="no-replace"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null)))
            {
                await noReplace.Ready.WaitAsync(TimeSpan.FromSeconds(30));string original=(await session.PreviewTextAsync(remote)).Text;var unavailable=await noReplace.PlanBatchAsync(true,[new(file,remote)]);
                await Reject(async()=>await noReplace.ExecuteBatchAsync(unavailable,SFTPConflictChoice.Replace,data),"unsupported atomic replacement fails without unlink fallback");Check((await session.PreviewTextAsync(remote)).Text==original,"unsupported replacement retains existing destination contents");noReplace.Dispose();await noReplace.Completion;
            }
            await registry.RetireAsync(session);
        }
        finally{session.Dispose();await session.Completion;}
        Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSFTPHandles==0,"alignment transfers release all native resources");Console.WriteLine($"PASS alignment {count} checks");
    }
}
