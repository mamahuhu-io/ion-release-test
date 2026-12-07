using Ion.Platform;
static class SFTPSyncRootChecks
{
    public static async Task Run(string data)
    {
        int checks=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;Console.WriteLine("PASS ROOT "+name);}
        string local=Path.Combine(data,"project"),sibling=Path.Combine(data,"sibling");Directory.CreateDirectory(local);Directory.CreateDirectory(sibling);
        foreach(string name in new[]{"same.txt","changed.txt","other.txt"})File.WriteAllText(Path.Combine(local,name),"PUBLIC ORIGINAL "+name);
        File.WriteAllText(Path.Combine(sibling,"same.txt"),"PUBLIC SIBLING DISTRACTION");
        using var session=new SSHSession([new SSHHost{Connection=new(){Alias="PUBLIC-root",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"}],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));await session.Ready;
        string parent="/uploads/root-proof-"+Guid.NewGuid().ToString("N");await session.MakeDirectoryAsync("/uploads",parent.Split('/').Last());
        await session.ExecuteBatchAsync(await session.PlanBatchAsync(true,[new(local,parent+"/project"),new(sibling,parent+"/sibling")]),SFTPConflictChoice.Stop,data);
        var listing=await session.ListDirectoryAsync(parent);string selected=SFTPSyncRootSelection.Resolve(listing.Path,[listing.Entries.Single(e=>e.Name=="project")]);Check(selected==parent+"/project","selected child root remains separate from parent and sibling");
        var options=new SFTPSyncOptions(ComparesContents:true);var baseline=await session.PlanSyncAsync(true,local,selected,options:options);Check(baseline.ChangeCount==0&&baseline.Items.Count(i=>i.Action==SFTPSyncAction.Identical)==3,"unchanged three-file tree produces zero SHA256 changes despite sibling distraction");
        File.WriteAllText(Path.Combine(local,"changed.txt"),"PUBLIC SINGLE MODIFICATION");var upload=await session.PlanSyncAsync(true,local,selected,options:options);
        Check(upload.ChangeCount==1&&upload.Items.Single(i=>i.Action==SFTPSyncAction.Changed).RelativePath=="changed.txt","one edited file produces exactly one total upload change");
        Check(upload.Items.Count(i=>i.Action==SFTPSyncAction.Identical)==2&&!upload.Items.Any(i=>i.RelativePath.Contains("sibling")),"unchanged files stay identical and sibling items never enter preview");
        var download=await session.PlanSyncAsync(false,local,selected,options:options);Check(download.ChangeCount==1&&download.Items.Single(i=>i.Action==SFTPSyncAction.Changed).RelativePath=="changed.txt","download direction also produces exactly one change within selected roots");
        var text=await session.PreviewSyncTextAsync(upload,"same.txt");Check(text.Local=="PUBLIC ORIGINAL same.txt"&&text.Remote==text.Local&&text.LocalSHA256==text.RemoteSHA256,"comparison reads selected child's same-name file rather than sibling distraction");
        session.Dispose();await session.Completion;Console.WriteLine("ROOT_CHECKS="+checks);
    }
}
