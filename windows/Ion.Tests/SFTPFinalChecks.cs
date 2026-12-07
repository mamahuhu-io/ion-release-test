using Ion.Platform;
using System.Text;

static class SFTPFinalChecks
{
    static void Check(bool ok,string name){if(!ok)throw new Exception(name);Console.WriteLine("PASS W4d "+name);}
    static SSHSession Connect(string user="fixture")=>new([new SSHHost {Connection=new() {Alias=user,Hostname="127.0.0.1",Port=22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
    static async Task Reject(Func<Task> action,string name){try{await action();}catch(Exception e) when(e is IOException or InvalidDataException or OperationCanceledException or DecoderFallbackException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
    public static async Task Run(string data)
    {
        if(Directory.Exists(data))throw new IOException("Use new isolated W4d data directory.");Directory.CreateDirectory(data);
        using(var s=Connect())
        {
            await s.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var utf8=await s.PreviewTextAsync("/preview/utf8.txt");Check(utf8.Encoding=="UTF-8" && utf8.Text=="PUBLIC 中文😀\n<not-markup>\ttext","UTF-8 Unicode and markup remain literal text");
            Check((await s.PreviewTextAsync("/preview/utf8-bom.txt")).Text=="PUBLIC 中文","UTF-8 BOM handled without replacement characters");
            foreach(string name in new[]{"utf16le.txt","utf16be.txt"})Check((await s.PreviewTextAsync("/preview/"+name)).Text=="PUBLIC 中文😀",name+" strict BOM decoding");
            Check((await s.PreviewTextAsync("/preview/empty.txt")).Text=="","empty text preview");
            Check((await s.PreviewTextAsync("/preview/limit.txt")).Bytes==SSHSession.MaximumPreviewBytes,"exact preview byte limit accepted");
            foreach(string file in new[]{"/preview/binary.bin","/preview/invalid.txt","/preview/odd-utf16.txt","/preview/over.txt","/preview-link","/directory-link/hello.txt","/preview","/denied/file","/missing-file"})await Reject(async()=>await s.PreviewTextAsync(file),"preview rejects "+file);
            Check((await s.PreviewTextAsync("/preview/bidi.txt")).Text=="PUBLIC\\u{202E}TXT","bidirectional formatting rendered visibly");
            using(var cancelled=new CancellationTokenSource()){cancelled.Cancel();await Reject(async()=>await s.PreviewTextAsync("/preview/utf8.txt",cancelled.Token),"pre-cancelled preview");}
            Check(!Directory.EnumerateFiles(data).Any(),"preview produces no local files or transfer journals");
            string local=Path.Combine(data,"source");Directory.CreateDirectory(Path.Combine(local,"empty"));File.WriteAllText(Path.Combine(local,"same.txt"),"SAME");File.WriteAllText(Path.Combine(local,"change.txt"),"AAAA");
            string remote="/uploads/sync-"+Guid.NewGuid().ToString("N");
            var first=await s.PlanSyncAsync(true,local,remote);Check(first.Items.Count(i=>i.Action==SFTPSyncAction.CopyNew)==2 && first.Items.Count(i=>i.Action==SFTPSyncAction.Directory)==2,"sync new tree includes empty directories");
            Check(!(await s.ListDirectoryAsync("/uploads")).Entries.Any(i=>i.Name==remote.Split('/').Last()) && !Directory.EnumerateFiles(data,"sftp-transfer-*.json").Any(),"sync preview creates neither destination nor journal");
            var sent=await s.ExecuteSyncAsync(first,SFTPConflictChoice.Stop,data);Check(sent.Completed==2,"sync executes new tree with verified transfers");
            var same=await s.PlanSyncAsync(true,local,remote);Check(same.Items.Count(i=>i.Action==SFTPSyncAction.Identical)==2,"sync recognizes identical content using SHA256");
            var skipped=await s.ExecuteSyncAsync(same,SFTPConflictChoice.Stop,data);Check(skipped.Completed==0 && skipped.Skipped==2,"identical files skipped even under stop strategy");
            using(var other=Connect("slow-transfer")){await other.Ready;await Reject(async()=>await other.ExecuteSyncAsync(same,SFTPConflictChoice.Stop,data),"sync plan bound to verified endpoint identity");other.Dispose();await other.Completion;}
            string extra=Path.Combine(data,"extra.txt");File.WriteAllText(extra,"TARGET ONLY");var added=await s.TransferFileAsync(true,extra,remote+"/target-only.txt",data);await added.Result;
            var extraPlan=await s.PlanSyncAsync(true,local,remote);Check(extraPlan.Items.Any(i=>i.RelativePath=="target-only.txt" && i.Action==SFTPSyncAction.TargetOnly),"target-only file explicitly retained in preview");
            string change=Path.Combine(local,"change.txt");var mtime=File.GetLastWriteTimeUtc(change);File.WriteAllText(change,"BBBB");File.SetLastWriteTimeUtc(change,mtime);
            var changed=await s.PlanSyncAsync(true,local,remote);Check(changed.Items.Count(i=>i.Action==SFTPSyncAction.Changed)==1,"same-size same-time different content detected");
            await Reject(async()=>await s.ExecuteSyncAsync(changed,SFTPConflictChoice.Stop,data),"changed sync file requires explicit conflict choice");
            var kept=await s.ExecuteSyncAsync(changed,SFTPConflictChoice.KeepBoth,data);Check(kept.Completed==1 && kept.Skipped==1,"keep both copies only changed file and skips identical");
            Check((await s.PreviewTextAsync(remote+"/change.txt")).Text=="AAAA" && (await s.PreviewTextAsync(remote+"/target-only.txt")).Text=="TARGET ONLY","original and target-only content preserved");
            var stale=await s.PlanSyncAsync(true,local,remote);File.WriteAllText(change,"CCCC");File.SetLastWriteTimeUtc(change,mtime);
            int journals=Directory.GetFiles(data,"sftp-transfer-*.json").Length;await Reject(async()=>await s.ExecuteSyncAsync(stale,SFTPConflictChoice.KeepBoth,data),"same-metadata source edit invalidates sync preview");Check(Directory.GetFiles(data,"sftp-transfer-*.json").Length==journals,"stale sync fails before first write/journal");
            string download=Path.Combine(data,"download");var down=await s.PlanSyncAsync(false,download,remote);var got=await s.ExecuteSyncAsync(down,SFTPConflictChoice.Stop,data);Check(got.Completed>=3 && File.ReadAllText(Path.Combine(download,"change.txt"))=="AAAA" && Directory.Exists(Path.Combine(download,"empty")),"remote-to-local sync executes complete tree");
            var targetChanged=await s.PlanSyncAsync(false,download,remote);string target=Path.Combine(download,"same.txt");var time=File.GetLastWriteTimeUtc(target);File.WriteAllText(target,"EDIT");File.SetLastWriteTimeUtc(target,time);
            await Reject(async()=>await s.ExecuteSyncAsync(targetChanged,SFTPConflictChoice.KeepBoth,data),"same-metadata local target edit invalidates sync preview");Check(File.ReadAllText(target)=="EDIT","concurrent target edit preserved");
            var downConflict=await s.PlanSyncAsync(false,download,remote);var downSkip=await s.ExecuteSyncAsync(downConflict,SFTPConflictChoice.Skip,data);Check(downSkip.Completed==0 && File.ReadAllText(target)=="EDIT","download sync explicit skip preserves changed local target");
            var downKeep=await s.ExecuteSyncAsync(downConflict,SFTPConflictChoice.KeepBoth,data);Check(downKeep.Completed==1 && File.ReadAllText(target)=="EDIT" && Directory.GetFiles(download,"same.txt.ion-copy-*").Length==1,"download sync keep both preserves local edit");
            var directoryChanged=await s.PlanSyncAsync(false,download,remote);File.WriteAllText(Path.Combine(download,"new-target.txt"),"NEW");await Reject(async()=>await s.ExecuteSyncAsync(directoryChanged,SFTPConflictChoice.Skip,data),"target membership change invalidates preview");
            string caseRoot=Path.Combine(data,"case-source");Directory.CreateDirectory(caseRoot);File.WriteAllText(Path.Combine(caseRoot,"lower.txt"),"CASE");string caseRemote="/uploads/sync-case-"+Guid.NewGuid().ToString("N");var caseInitial=await s.PlanSyncAsync(true,caseRoot,caseRemote);await s.ExecuteSyncAsync(caseInitial,SFTPConflictChoice.Stop,data);
            File.Move(Path.Combine(caseRoot,"lower.txt"),Path.Combine(caseRoot,"temporary.txt"));File.Move(Path.Combine(caseRoot,"temporary.txt"),Path.Combine(caseRoot,"LOWER.txt"));
            await Reject(async()=>await s.PlanSyncAsync(true,caseRoot,caseRemote),"cross-side case mismatch rejected before conflict decisions");
            await Reject(async()=>await s.PlanSyncAsync(true,extra,remote+"/not-directory"),"sync requires directory root");
            using(var cancel=new CancellationTokenSource()){cancel.Cancel();await Reject(async()=>await s.PlanSyncAsync(false,download,remote,cancel.Token),"sync planning cancellation");}
            s.Dispose();await s.Completion;
        }
        using(var slow=Connect("slow-transfer"))
        {
            await slow.Ready.WaitAsync(TimeSpan.FromSeconds(30));using var cancel=new CancellationTokenSource();
            var preview=slow.PreviewTextAsync("/preview/limit.txt",cancel.Token);await Task.Delay(100);cancel.Cancel();await Reject(async()=>await preview,"active preview cancellation drains protocol");
            Check((await slow.PreviewTextAsync("/preview/utf8.txt")).Text.Contains("PUBLIC"),"same connection usable after cancelled preview");
            slow.Dispose();await slow.Completion;
        }
        using(var lost=Connect("slow-transfer"))
        {
            await lost.Ready;var read=lost.PreviewTextAsync("/preview/limit.txt");await Task.Delay(100);lost.Send(Encoding.UTF8.GetBytes("drop\n"));await Reject(async()=>await read,"network interruption rejects preview without partial display");await lost.Completion;
        }
        Check(SSHSession.ActiveNativeSFTPHandles==0 && SSHSession.ActiveNativeSFTPSubsystems==0 && SSHSession.ActiveNativeSessions==0,"all SSH and SFTP handles released");
    }
}
