using Ion.Platform;
static class SFTPSyncUnifiedChecks
{
    static int checks;
    static void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS SYNC "+name);}
    static async Task Reject(Func<Task> action,string name){try{await action();}catch(Exception ex)when(ex is IOException or InvalidDataException or InvalidOperationException or OperationCanceledException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
    public static async Task Paths(string data)
    {
        Directory.CreateDirectory(data);string local=Path.Combine(data,"source");Directory.CreateDirectory(local);string name="e\u0301.txt";File.WriteAllText(Path.Combine(local,name),"PUBLIC UNICODE PATH");
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-sync-paths",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready;
        string remote="/uploads/sync-paths-"+Guid.NewGuid().ToString("N");await session.ExecuteBatchAsync(await session.PlanBatchAsync(true,[new(local,remote)]),SFTPConflictChoice.Stop,data);
        var plan=await session.PlanSyncAsync(true,local,remote,options:new(ComparesContents:true));string key=plan.Items.Single(i=>i.Action==SFTPSyncAction.Identical).RelativePath;
        Check(plan.PathsFor(key).Local.EndsWith(name,StringComparison.Ordinal),"comparison retains raw local Unicode path");Check(plan.PathsFor(key).Remote.EndsWith(name,StringComparison.Ordinal),"comparison retains raw remote Unicode path");
        Check(plan.CanPreview(key)&&!plan.CanPreview("."),"preview eligibility rejects directories");var preview=await session.PreviewSyncTextAsync(plan,key);Check(preview.Local=="PUBLIC UNICODE PATH"&&preview.Remote==preview.Local,"comparison reads decomposed Unicode names without reconstructing normalized paths");
        File.WriteAllText(Path.Combine(local,"new.txt"),"PUBLIC NEW");var newPlan=await session.PlanSyncAsync(true,local,remote,options:new(ComparesContents:true));Check((await session.PreviewSyncTextAsync(newPlan,"new.txt")).Remote==null,"source-only file reports intentional remote absence");
        var entry=(await session.ListDirectoryAsync(remote)).Entries.Single(e=>e.Name==name);await session.DeleteEntryAsync(remote,entry);await Reject(()=>session.PreviewSyncTextAsync(plan,key),"previously existing remote disappearance is an error, not an absent pane");
        session.Dispose();await session.Completion;Console.WriteLine("SYNC_PATH_CHECKS="+checks);
    }
    public static async Task Run(string data)
    {
        Directory.CreateDirectory(data);
        var folder=new SFTPEntry("project",0,0,0x4000);
        Check(SFTPSyncRootSelection.Resolve("/uploads",[folder])=="/uploads/project","selected folder entry resolves child rather than its parent");
        Check(SFTPSyncRootSelection.Resolve("/uploads",[])=="/uploads","empty selection resolves current folder");
        await Reject(()=>{SFTPSyncRootSelection.Resolve("/uploads",[new("file",0,0,0x8000)]);return Task.CompletedTask;},"file selection cannot silently synchronize parent");
        await Reject(()=>{SFTPSyncRootSelection.Resolve("/uploads",[folder,folder]);return Task.CompletedTask;},"multiple selections cannot silently synchronize parent");
        Check(new SFTPSyncOptions(Exclusions:" cache ; \"semi;colon\" ; \"a\"\"b\"\n中文").ParseExclusions().SequenceEqual(new[]{"cache","semi;colon","a\"b","中文"}),"exclusions support quoting, escaped quotes and newlines");
        foreach(string invalid in new[]{"../parent","/absolute","C:\\folder","*.tmp","\"unfinished","\"closed\"tail","\"\""})await Reject(()=>{new SFTPSyncOptions(Exclusions:invalid).ParseExclusions();return Task.CompletedTask;},"reject invalid exclusion "+invalid);
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-sync",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
        await session.Ready.WaitAsync(TimeSpan.FromSeconds(30));string source=Path.Combine(data,"source");Directory.CreateDirectory(source);Directory.CreateDirectory(Path.Combine(source,"cache"));Directory.CreateDirectory(Path.Combine(source,"empty"));
        File.WriteAllText(Path.Combine(source,"same.txt"),"PUBLIC SAME");File.WriteAllText(Path.Combine(source,"change.txt"),"PUBLIC OLD");File.WriteAllText(Path.Combine(source,"cache","retained.txt"),"PUBLIC CACHE");File.WriteAllText(Path.Combine(source,".hidden"),"PUBLIC HIDDEN");
        string remote="/uploads/sync-unified-"+Guid.NewGuid().ToString("N");await session.ExecuteBatchAsync(await session.PlanBatchAsync(true,[new(source,remote)]),SFTPConflictChoice.Stop,data);
        string extra=Path.Combine(data,"extra.txt");File.WriteAllText(extra,"PUBLIC EXTRA");var transfer=await session.TransferFileAsync(true,extra,remote+"/extra.txt",data);await transfer.Result;
        await session.MakeDirectoryAsync(remote,"obsolete");await session.MakeDirectoryAsync(remote,"protected");var protectedFile=await session.TransferFileAsync(true,extra,remote+"/protected/.hidden",data);await protectedFile.Result;
        File.WriteAllText(Path.Combine(source,"change.txt"),"PUBLIC NEW CONTENT");File.WriteAllText(Path.Combine(source,"new.txt"),"PUBLIC NEW");
        for(int i=0;i<2100;i++)File.WriteAllText(Path.Combine(source,"cache","excluded-"+i),"IGNORED");
        string siblingRemote=remote+"-sibling";await session.MakeDirectoryAsync("/uploads",siblingRemote.Split('/').Last());var distract=await session.TransferFileAsync(true,extra,siblingRemote+"/same.txt",data);await distract.Result;
        var selectedRoot=SFTPSyncRootSelection.Resolve("/uploads",[new(remote.Split('/').Last(),0,0,0x4000)]);
        Check(selectedRoot==remote,"browser selected-root resolution reaches the actual seeded folder");
        var options=new SFTPSyncOptions(ComparesContents:true,DeletesTargetOnly:true,Exclusions:"cache");
        var plan=await session.PlanSyncAsync(true,source,selectedRoot,options:options);
        Check(plan.Items.Count(i=>i.Action==SFTPSyncAction.Changed)==1&&!plan.Items.Any(i=>i.RelativePath.Contains("sibling")),"SHA256 detects exactly one changed file and excludes sibling tree");
        Check(!plan.Items.Any(i=>i.RelativePath.Contains("excluded-")),"excluded directories are pruned before traversal and object limits");
        Check(plan.Items.Any(i=>i.RelativePath=="change.txt"&&i.Action==SFTPSyncAction.Changed),"changed source shown as changed");
        Check(plan.Items.Any(i=>i.RelativePath=="same.txt"&&i.Action==SFTPSyncAction.Identical),"SHA256 identical detection");
        Check(plan.Items.Any(i=>i.RelativePath=="new.txt"&&i.Action==SFTPSyncAction.CopyNew),"new source shown as add");
        Check(plan.DeletionCount==2&&plan.Items.Any(i=>i.RelativePath=="extra.txt"&&i.Action==SFTPSyncAction.Delete),"mirror previews explicit file and empty-directory deletions");
        Check(!plan.Items.Any(i=>i.RelativePath.StartsWith("protected")&&i.Action==SFTPSyncAction.Delete),"hidden descendant protects target ancestor");
        Check(plan.Items.Any(i=>i.RelativePath.StartsWith("cache")&&i.Action==SFTPSyncAction.Excluded)&&plan.Items.Any(i=>i.RelativePath==".hidden"&&i.Action==SFTPSyncAction.Excluded),"hidden and excluded paths reported as retained");
        await Reject(()=>session.ExecuteSyncAsync(plan,SFTPConflictChoice.Replace,data),"mirror cannot execute without explicit deletion confirmation");
        Check(await session.InspectPathAsync(remote+"/extra.txt")!=null,"unconfirmed mirror makes no deletion");
        var text=await session.PreviewSyncTextAsync(plan,"change.txt");Check(text.Local=="PUBLIC NEW CONTENT"&&text.Remote=="PUBLIC OLD","bounded comparison shows both current text snapshots");
        Check(text.LocalSHA256 is {Length:64}&&text.RemoteSHA256 is {Length:64}&&text.LocalSHA256!=text.RemoteSHA256&&text.LocalBytes==18&&text.RemoteBytes==10,"comparison exposes raw-byte SHA256 and sizes for both paired files");
        using(var cancelled=new CancellationTokenSource()){cancelled.Cancel();await Reject(()=>session.ExecuteSyncAsync(plan,SFTPConflictChoice.Replace,data,token:cancelled.Token,deletionConfirmed:true),"cancel before execution writes nothing");}
        var done=await session.ExecuteSyncAsync(plan,SFTPConflictChoice.Replace,data,deletionConfirmed:true);
        Check((await session.PreviewTextAsync(remote+"/change.txt")).Text=="PUBLIC NEW CONTENT","confirmed sync replaces changed target");
        Check((await session.PreviewTextAsync(remote+"/new.txt")).Text=="PUBLIC NEW","confirmed sync adds new files");
        Check(await session.InspectPathAsync(remote+"/extra.txt")==null&&await session.InspectPathAsync(remote+"/obsolete")==null,"confirmed mirror deletes only explicit targets");
        Check(await session.InspectPathAsync(remote+"/cache/retained.txt")!=null&&await session.InspectPathAsync(remote+"/protected/.hidden")!=null,"mirror retains exclusions and hidden descendants");
        var unchanged=await session.PlanSyncAsync(true,source,remote,options:options);Check(unchanged.ChangeCount==0,"repeat content preview has no runnable changes");
        string download=Path.Combine(data,"download");await session.ExecuteBatchAsync(await session.PlanBatchAsync(false,[new(download,remote)]),SFTPConflictChoice.Stop,data);
        File.WriteAllText(Path.Combine(download,"change.txt"),"PUBLIC LOCAL OLD");File.WriteAllText(Path.Combine(download,"delete.txt"),"PUBLIC DELETE");Directory.CreateDirectory(Path.Combine(download,"old-dir"));File.WriteAllText(Path.Combine(download,"old-dir","nested.txt"),"PUBLIC NESTED");
        string windowsHidden=Path.Combine(download,"hidden-target");Directory.CreateDirectory(windowsHidden);string hiddenFile=Path.Combine(windowsHidden,"keep.txt");File.WriteAllText(hiddenFile,"PUBLIC HIDDEN");File.SetAttributes(hiddenFile,FileAttributes.Hidden);
        var down=await session.PlanSyncAsync(false,download,remote,options:options);
        Check(!down.Items.Any(i=>i.RelativePath=="hidden-target"&&i.Action==SFTPSyncAction.Delete),"Windows hidden attribute protects parent directory");
        await session.ExecuteSyncAsync(down,SFTPConflictChoice.Replace,data,deletionConfirmed:true);
        Check(!File.Exists(Path.Combine(download,"delete.txt"))&&!Directory.Exists(Path.Combine(download,"old-dir")),"download mirror deletes local files and directories by checked handles");
        Check(File.Exists(hiddenFile)&&File.ReadAllText(Path.Combine(download,"change.txt"))=="PUBLIC NEW CONTENT","download mirror preserves hidden data and updates existing file");
        var stale=await session.PlanSyncAsync(true,source,remote,options:options);File.AppendAllText(Path.Combine(source,"new.txt")," STALE");await Reject(()=>session.ExecuteSyncAsync(stale,SFTPConflictChoice.Replace,data,deletionConfirmed:true),"source change invalidates old preview before writes");
        var normal=await session.PlanSyncAsync(false,download,remote,options:new(IncludesHidden:true,ComparesContents:false));Check(!normal.Options.ComparesContents&&!normal.Options.DeletesTargetOnly,"metadata mode and non-mirror options stay explicit");
        var remoteSame=await session.InspectPathAsync(remote+"/same.txt");string same=Path.Combine(source,"same.txt");File.WriteAllText(same,"PUBLIC DIFF");File.SetLastWriteTimeUtc(same,DateTimeOffset.FromUnixTimeSeconds((long)remoteSame!.ModifiedUnixSeconds!.Value).UtcDateTime);
        var fast=await session.PlanSyncAsync(true,source,remote,options:new(Exclusions:"cache"));Check(fast.Items.Any(i=>i.RelativePath=="same.txt"&&i.Action==SFTPSyncAction.Identical),"metadata mode explicitly treats equal size/date as unchanged");
        var accurate=await session.PlanSyncAsync(true,source,remote,options:options);Check(accurate.Items.Any(i=>i.RelativePath=="same.txt"&&i.Action==SFTPSyncAction.Changed),"optional SHA256 detects equal-size equal-time changed content");
        File.WriteAllText(Path.Combine(download,"stale-delete.txt"),"PUBLIC STALE");var mirrorStale=await session.PlanSyncAsync(false,download,remote,options:options);var saved=File.GetLastWriteTimeUtc(Path.Combine(download,"stale-delete.txt"));File.WriteAllText(Path.Combine(download,"stale-delete.txt"),"PUBLIC OTHER");File.SetLastWriteTimeUtc(Path.Combine(download,"stale-delete.txt"),saved);
        await Reject(()=>session.ExecuteSyncAsync(mirrorStale,SFTPConflictChoice.Replace,data,deletionConfirmed:true),"same-size same-time changed deletion target invalidates preview");Check(File.ReadAllText(Path.Combine(download,"stale-delete.txt"))=="PUBLIC OTHER","stale mirror preserves changed target");
        session.Dispose();await session.Completion;Check(SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"sync releases native SFTP resources");Console.WriteLine("SYNC_CHECKS="+checks);
    }
}
