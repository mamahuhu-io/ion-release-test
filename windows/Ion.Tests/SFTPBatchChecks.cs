using Ion.Platform;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

static class SFTPBatchChecks
{
    static void Check(bool ok,string name){if(!ok)throw new Exception(name);Console.WriteLine("PASS W4c "+name);}
    static SSHSession Connect(string user="fixture")=>new([new SSHHost {Connection=new() {Alias=user,Hostname="127.0.0.1",Port=22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
    static async Task Reject(Func<Task> action,string name){try{await action();}catch(Exception e) when(e is IOException or InvalidDataException or OperationCanceledException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
    static string Hash(string path){using var f=File.OpenRead(path);return Convert.ToHexString(SHA256.HashData(f));}
    static async Task Until(SFTPTransfer t,Func<SFTPTransferProgress,bool> predicate)
    {using var deadline=new CancellationTokenSource(TimeSpan.FromMinutes(3));while(!predicate(t.Progress)){if(t.Result.IsCompleted)throw new Exception("Transfer ended too early: "+t.Progress);await Task.Delay(1,deadline.Token);}}
    static async Task<SFTPTransfer> CancelPartial(SSHSession s,bool upload,string local,string remote,string data)
    {
        var t=await s.TransferFileAsync(upload,local,remote,data);await Until(t,p=>p.Phase=="Transferring" && p.Bytes>=65536);t.Cancel();
        try{await t.Result;throw new Exception("Cancellation ignored");}catch(OperationCanceledException){}
        Check(t.Progress.Bytes>0 && t.Progress.TemporaryPath!=null,"cancelled transfer retains a nonempty owned fragment");return t;
    }
    public static async Task Run(string data)
    {
        if(Directory.Exists(data))throw new IOException("Use new isolated W4c data directory.");Directory.CreateDirectory(data);
        string source=Path.Combine(data,"tree");Directory.CreateDirectory(Path.Combine(source,"中文😀"));Directory.CreateDirectory(Path.Combine(source,"empty"));
        File.WriteAllText(Path.Combine(source,"root.txt"),"PUBLIC BATCH ROOT");File.WriteAllText(Path.Combine(source,"中文😀","子.txt"),"PUBLIC CHILD 中文");
        string remote="/uploads/batch-"+Guid.NewGuid().ToString("N");
        using(var s=Connect())
        {
            await s.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var plan=await s.PlanBatchAsync(true,[new(source,remote)]);Check(plan.Items.Length==5 && plan.Conflicts==0,"recursive upload scan includes Unicode and empty directories");
            Check(!Directory.GetFiles(data,"sftp-transfer-*.json").Any(),"planning creates no transfer journals or destination writes");
            var sent=await s.ExecuteBatchAsync(plan,SFTPConflictChoice.Stop,data);Check(sent.Completed==2 && sent.Skipped==0,"recursive upload creates directories and transfers files");
            string target=Path.Combine(data,"download");var down=await s.PlanBatchAsync(false,[new(target,remote)]);var received=await s.ExecuteBatchAsync(down,SFTPConflictChoice.Stop,data);
            Check(received.Completed==2 && Directory.Exists(Path.Combine(target,"empty")) && File.ReadAllText(Path.Combine(target,"中文😀","子.txt"))=="PUBLIC CHILD 中文","recursive download preserves Unicode tree and empty directory");
            var conflict=await s.PlanBatchAsync(true,[new(source,remote)]);Check(conflict.Conflicts==2,"plan exposes existing file conflicts");
            await Reject(async()=>await s.ExecuteBatchAsync(conflict,SFTPConflictChoice.Stop,data),"explicit stop rejects conflicting plan");
            var skipped=await s.ExecuteBatchAsync(conflict,SFTPConflictChoice.Skip,data);Check(skipped.Skipped==2 && skipped.Completed==0,"explicit skip preserves existing targets");
            var copies=await s.ExecuteBatchAsync(conflict,SFTPConflictChoice.KeepBoth,data);Check(copies.Completed==2,"explicit keep-both uses unique new filenames");
            var listing=await s.ListDirectoryAsync(remote);Check(listing.Entries.Any(e=>e.Name.StartsWith("root.txt.ion-copy-")),"keep-both original remains and copy is separately named");
            var multi=await s.PlanBatchAsync(true,[new(Path.Combine(source,"root.txt"),remote+"/multi-one"),new(Path.Combine(source,"中文😀","子.txt"),remote+"/multi-two")]);Check((await s.ExecuteBatchAsync(multi,SFTPConflictChoice.Stop,data)).Completed==2,"multiple explicit selections execute sequentially");
            string changedTarget="/uploads/changed-"+Guid.NewGuid().ToString("N");var changed=await s.PlanBatchAsync(true,[new(source,changedTarget)]);File.AppendAllText(Path.Combine(source,"root.txt"),"changed");
            await Reject(async()=>await s.ExecuteBatchAsync(changed,SFTPConflictChoice.Stop,data),"source modification after preview invalidates plan before writes");
            await Reject(async()=>await s.PlanBatchAsync(false,[new(Path.Combine(data,"collision"),"/case-collision")]),"case-insensitive destination collision rejected before writes");
            await Reject(async()=>await s.PlanBatchAsync(false,[new(Path.Combine(data,"reserved"),"/reserved")]),"reserved Windows destination component rejected");
            await Reject(async()=>await s.PlanBatchAsync(false,[new(Path.Combine(data,"link"),"/directory-link")]),"remote source symlink rejected");
            await Reject(async()=>await s.PlanBatchAsync(false,[new(Path.Combine(data,"normalized"),"/normalized-collision")]),"Unicode-normalized destination collision rejected");
            string deep=Path.Combine(data,"deep"),leaf=deep;Directory.CreateDirectory(leaf);for(int i=0;i<18;i++){leaf=Path.Combine(leaf,"d");Directory.CreateDirectory(leaf);}
            await Reject(async()=>await s.PlanBatchAsync(true,[new(deep,"/uploads/depth-"+Guid.NewGuid().ToString("N"))]),"recursive depth bound rejects oversized plan");
            using(var cancel=new CancellationTokenSource()){cancel.Cancel();await Reject(async()=>await s.PlanBatchAsync(true,[new(source,remote)],cancel.Token),"scan cancellation");}
            string junction=Path.Combine(data,"junction");var junctionStart=new System.Diagnostics.ProcessStartInfo("cmd.exe") {UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true};foreach(string a in new[]{"/d","/c","mklink","/j",junction,source})junctionStart.ArgumentList.Add(a);
            using(var child=System.Diagnostics.Process.Start(junctionStart)!){await child.WaitForExitAsync();if(child.ExitCode!=0)throw new Exception("Could not create isolated junction: "+await child.StandardError.ReadToEndAsync());}
            await Reject(async()=>await s.PlanBatchAsync(true,[new(junction,remote+"/junction")]),"local source reparse point rejected");
            var junctionPlan=await s.PlanBatchAsync(false,[new(Path.Combine(junction,"should-not-write.txt"),remote+"/root.txt")]);await Reject(async()=>await s.ExecuteBatchAsync(junctionPlan,SFTPConflictChoice.Stop,data),"local target reparse parent rejected before write");
            var tooMany=Enumerable.Range(0,65).Select(i=>new SFTPBatchSelection(source,remote+"/many"+i)).ToArray();
            await Reject(async()=>await s.PlanBatchAsync(true,tooMany),"selection count is bounded before scanning");
            string membershipTarget="/uploads/membership-"+Guid.NewGuid().ToString("N");var membership=await s.PlanBatchAsync(true,[new(source,membershipTarget)]);var directoryTime=Directory.GetLastWriteTimeUtc(source);File.WriteAllText(Path.Combine(source,"added.txt"),"PUBLIC ADDED");Directory.SetLastWriteTimeUtc(source,directoryTime);
            await Reject(async()=>await s.ExecuteBatchAsync(membership,SFTPConflictChoice.Stop,data),"directory membership change detected even with original timestamp");
            s.Dispose();await s.Completion;
        }
        await Recovery(data);
    }
    public static async Task RecoveryOnly(string data)
    {
        if(Directory.Exists(data))throw new IOException("Use new recovery fixture directory.");Directory.CreateDirectory(data);await Recovery(data);
    }
    public static async Task ResumeChild(string record,string data)
    {
        using var s=Connect("slow-transfer");await s.Ready.WaitAsync(TimeSpan.FromSeconds(30));var t=await s.RecoverTransferAsync(record,data);var result=await t.Result;
        Check(result.ResumedBytes>0 && result.Phase=="Completed","fresh process verified resume");s.Dispose();await s.Completion;
    }
    static async Task Recovery(string data)
    {
        string large=Path.Combine(data,"resume-source.bin");byte[] block=new byte[65536];new Random(9).NextBytes(block);using(var f=File.Create(large))for(int i=0;i<64;i++)f.Write(block);
        string resumeRemote="/uploads/resume-"+Guid.NewGuid().ToString("N");
        using(var s=Connect("slow-transfer"))
        {
            await s.Ready.WaitAsync(TimeSpan.FromSeconds(30));
            var partial=await CancelPartial(s,true,large,resumeRemote,data);
            var resume=await s.RecoverTransferAsync(partial.Progress.JournalPath!,data);
            await Reject(async()=>await s.RecoverTransferAsync(partial.Progress.JournalPath!,data),"concurrent recovery ownership rejected");
            var restored=await resume.Result.WaitAsync(TimeSpan.FromMinutes(3));Check(restored.Phase=="Completed" && restored.ResumedBytes>0 && restored.SHA256==Hash(large),"upload resumes verified fragment and validates whole-file SHA256");
            string local=Path.Combine(data,"resume-download.bin");var partialDown=await CancelPartial(s,false,local,resumeRemote,data);
            var continued=await s.RecoverTransferAsync(partialDown.Progress.JournalPath!,data);var got=await continued.Result.WaitAsync(TimeSpan.FromMinutes(3));
            Check(got.ResumedBytes>0 && Hash(local)==Hash(large),"download resumes verified local fragment without retransferring prefix");
            await Reject(async()=>await s.RecoverTransferAsync(continued.Progress.JournalPath!,data),"completed record cannot be resumed");
            var corrupt=await CancelPartial(s,false,Path.Combine(data,"corrupt-download.bin"),resumeRemote,data);
            using(var f=File.Open(corrupt.Progress.TemporaryPath!,FileMode.Open,FileAccess.Write)){f.WriteByte(99);}
            var rejected=await s.RecoverTransferAsync(corrupt.Progress.JournalPath!,data);await Reject(async()=>await rejected.Result,"tampered fragment rejected before append");
            Check(!File.Exists(Path.Combine(data,"corrupt-download.bin")),"tampered fragment never becomes final target");
            var occupied=await CancelPartial(s,false,Path.Combine(data,"occupied-download.bin"),resumeRemote,data);string fragmentHash=Hash(occupied.Progress.TemporaryPath!);File.WriteAllText(Path.Combine(data,"occupied-download.bin"),"CONCURRENT-LOCAL-WINNER");
            var occupiedRetry=await s.RecoverTransferAsync(occupied.Progress.JournalPath!,data);await Reject(async()=>await occupiedRetry.Result,"recovery rejects an existing target before appending");
            Check(File.ReadAllText(Path.Combine(data,"occupied-download.bin"))=="CONCURRENT-LOCAL-WINNER" && Hash(occupied.Progress.TemporaryPath!)==fragmentHash,"recovery preserves concurrent target and old fragment");
            var persisted=await CancelPartial(s,true,large,"/uploads/child-recovery-"+Guid.NewGuid().ToString("N"),data);
            var start=new System.Diagnostics.ProcessStartInfo(Environment.ProcessPath!) {UseShellExecute=false,RedirectStandardOutput=true,RedirectStandardError=true};
            foreach(string a in new[]{"--w4-resume-child",persisted.Progress.JournalPath!,data})start.ArgumentList.Add(a);
            using(var child=System.Diagnostics.Process.Start(start)!)
            {
                var stdout=child.StandardOutput.ReadToEndAsync();var stderr=child.StandardError.ReadToEndAsync();await child.WaitForExitAsync().WaitAsync(TimeSpan.FromMinutes(3));
                string output=await stdout,error=await stderr;if(child.ExitCode!=0)throw new Exception("Fresh recovery process failed: "+output+error);Check(true,"fresh process resumes persisted record on a new verified SSH connection");
            }
            var changedSource=await CancelPartial(s,true,large,"/uploads/resume-changed-"+Guid.NewGuid().ToString("N"),data);var time=File.GetLastWriteTimeUtc(large);
            using(var f=File.Open(large,FileMode.Open,FileAccess.Write)){f.WriteByte(123);}File.SetLastWriteTimeUtc(large,time);
            var badSource=await s.RecoverTransferAsync(changedSource.Progress.JournalPath!,data);await Reject(async()=>await badSource.Result,"same-size same-time changed source rejected by full SHA256");
            var record=JsonNode.Parse(File.ReadAllText(partialDown.Progress.JournalPath!))!;record["identity"]="OTHER-ENDPOINT";string other=Path.Combine(data,"sftp-transfer-"+partialDown.Progress.Id.ToString("N")+".json");File.WriteAllText(other,record.ToJsonString());
            await Reject(async()=>await s.RecoverTransferAsync(other,data),"endpoint identity mismatch rejected");
            record["identity"]=JsonNode.Parse(File.ReadAllText(corrupt.Progress.JournalPath!))!["identity"]!.GetValue<string>();record["progress"]!["Phase"]="OutcomeUnknown";File.WriteAllText(other,record.ToJsonString());
            await Reject(async()=>await s.RecoverTransferAsync(other,data),"uncertain commit requires inspection instead of automatic retry");
            s.Dispose();await s.Completion;
        }
        using(var symlink=Connect("symlink-partial"))
        {
            await symlink.Ready.WaitAsync(TimeSpan.FromSeconds(30));var partial=await CancelPartial(symlink,true,large,"/uploads/link-recovery-"+Guid.NewGuid().ToString("N"),data);
            var rejected=await symlink.RecoverTransferAsync(partial.Progress.JournalPath!,data);await Reject(async()=>await rejected.Result,"remote fragment replaced by symlink rejected before append");symlink.Dispose();await symlink.Completion;
        }
        Check(SSHSession.ActiveNativeSessions==0 && SSHSession.ActiveNativeSFTPHandles==0 && SSHSession.ActiveNativeSFTPSubsystems==0,"all batch and recovery native handles released");
    }
}
