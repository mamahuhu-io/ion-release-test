using Ion.Platform;
using System.Text.Json.Nodes;

static class SFTPWorkflowChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Use a new isolated directory.");Directory.CreateDirectory(root);int checks=0;
        void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS UX2b "+name);}
        void Reject(Action action,string name){try{action();}catch(InvalidDataException){Check(true,name);return;}throw new Exception("Expected rejection: "+name);}
        string tree=Path.Combine(root,"中文 目录"),file=Path.Combine(root,"文件.txt");Directory.CreateDirectory(Path.Combine(tree,"empty"));File.WriteAllText(Path.Combine(tree,"child.txt"),"PUBLIC CHILD");File.WriteAllText(file,"PUBLIC FILE");
        var mixed=SFTPWorkflowSelection.Upload("/uploads",[tree,file]);Check(mixed.Length==2&&mixed[0].RemotePath=="/uploads/中文 目录","mixed sources preserve folder names and Unicode paths");
        Reject(()=>SFTPWorkflowSelection.Upload("/uploads",[]),"empty mixed selection rejected");Reject(()=>SFTPWorkflowSelection.Upload("/uploads",Enumerable.Repeat(file,65)),"source count bounded at 64");Reject(()=>SFTPWorkflowSelection.Upload("/uploads",[file,file]),"duplicate mixed targets rejected");
        var down=SFTPWorkflowSelection.Download("/uploads",[new("folder",null,null,0x4000),new("regular",1,null,0x8000)],root);Check(down.Length==2,"remote folders and regular files share one explicit mapping");
        foreach(string name in new[]{"../escape","..\\escape","F:escape","CON","a.","a\\b"})Reject(()=>SFTPWorkflowSelection.Download("/uploads",[new(name,1,null,0x8000)],root),"unsafe download leaf rejected: "+name);
        Reject(()=>SFTPWorkflowSelection.Download("/uploads",[new("link",1,null,0xa000)],root),"symbolic link rejected before planning");Reject(()=>SFTPWorkflowSelection.Download("/uploads",[new("unknown",1,null,null)],root),"unknown metadata rejected");Reject(()=>SFTPWorkflowSelection.Download("/uploads",[new("A",1,null,0x8000),new("a",1,null,0x8000)],root),"case-insensitive collision rejected");
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready;
        await using var registry=new SFTPTaskRegistry();var queue=registry.GetQueue(session,root);string remote="/uploads/ux2b-"+Guid.NewGuid().ToString("N");
        int scanned=0;var progress=new Inline(p=>scanned=p.Objects);var plan=await session.PlanBatchAsync(true,[new(tree,remote)],progress:progress);Check(scanned==3&&plan.Items.Length==3,"recursive preview reports actual bounded scan progress");
        Check((await queue.EnqueueBatchAsync(plan,SFTPConflictChoice.Stop,"recursive")).Completed==1,"recursive queue preserves empty folder and child content");
        var sync=await session.PlanSyncAsync(true,tree,remote);Check((await queue.EnqueueSyncAsync(sync,SFTPConflictChoice.Stop,"sync identical")).Skipped==1,"registered sync skips identical file in stop mode");
        File.WriteAllText(Path.Combine(tree,"new.txt"),"PUBLIC NEW");var fresh=await session.PlanSyncAsync(true,tree,remote);var syncResult=await queue.EnqueueSyncAsync(fresh,SFTPConflictChoice.Stop,"sync new");Check(syncResult.Completed==1&&syncResult.Skipped==1&&registry.Snapshot().Batches.Last().Batch.Skipped==1,"sync file counts enter application batch history");
        var stale=await session.PlanSyncAsync(true,tree,remote);File.AppendAllText(Path.Combine(tree,"child.txt")," CHANGED");try{await queue.EnqueueSyncAsync(stale,SFTPConflictChoice.KeepBoth,"stale sync");throw new Exception("Stale sync accepted");}catch(IOException){}
        Check(registry.Snapshot().Batches.Last().Batch.Phase=="Failed","sync revalidation failure becomes visible batch error");
        string completed=queue.Snapshot.First().Transfer.Progress.JournalPath!;
        string Clone(string phase,bool other=false){var json=JsonNode.Parse(File.ReadAllText(completed))!;Guid id=Guid.NewGuid();json["progress"]!["Id"]=id.ToString();json["progress"]!["Phase"]=phase;if(other)json["identity"]="OTHER";string path=Path.Combine(root,"sftp-transfer-"+id.ToString("N")+".json");File.WriteAllText(path,json.ToJsonString());return path;}
        string uncertain=Clone("OutcomeUnknown"),foreign=Clone("Cancelled",true),candidate=Clone("Cancelled"),oversized=Clone(new string('x',65));File.WriteAllText(Path.Combine(root,"sftp-transfer-invalid.json"),"{bad");
        var found=await session.FindRecoveriesAsync(root);Check(found.Single(c=>c.RecordPath==completed).Eligible==false,"completed journal is not a resume candidate");Check(found.Single(c=>c.RecordPath==uncertain) is {Eligible:false,Reason:"Inspect destination before retry"},"uncertain outcome requires destination inspection");Check(!found.Single(c=>c.RecordPath==foreign).Eligible,"candidate requires same verified endpoint identity");Check(found.Single(c=>c.RecordPath==candidate).Eligible,"eligible phase may proceed to full revalidation");Check(found.Any(c=>c.Phase=="Invalid"&&!c.Eligible),"malformed journal remains disabled and cannot break discovery");Check(found.Single(c=>c.RecordPath==oversized) is {Eligible:false,Phase:"Invalid"},"oversized metadata fields cannot fill candidate memory");
        var attempted=await queue.RecoverAsync(candidate,"recheck missing fragment");try{await attempted.Result;throw new Exception("Missing fragment accepted");}catch(IOException){}
        Check(attempted.Progress.Phase=="Failed","candidate hint never bypasses backend fragment or target checks");
        await registry.RetireAsync(session);session.Dispose();await session.Completion;Check(SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSessions==0,"workflow resources released");Console.WriteLine($"PASS UX2b {checks} checks");
    }
    sealed class Inline(Action<SFTPScanProgress> report):IProgress<SFTPScanProgress>{public void Report(SFTPScanProgress value)=>report(value);}
}
