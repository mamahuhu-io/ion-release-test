using Ion.Platform;
using System.Text.Json;

static class SSHCatalogChecks
{
    public static async Task Run(string root)
    {
        if(Directory.Exists(root))throw new IOException("Fresh isolated directory required.");Directory.CreateDirectory(root);int count=0;void Check(bool ok,string text){if(!ok)throw new Exception(text);count++;Console.WriteLine("PASS UX3a "+text);}
        var doc=new SSHDocument();doc.AddGroup("team");var parent=doc.GroupChoices.Single().Id;doc.AddGroup("child",parent.ToString());Guid child=doc.GroupChoices.Single(g=>g.ParentId==parent).Id;
        doc.Upsert(new(){Connection=new(){Alias="A2",Hostname="vault.invalid",User="public"},Password="PUBLIC-SECRET"},"中文 服务器",child.ToString(),"生产,linux",true);doc.Upsert(new(){Connection=new(){Alias="plain",Hostname="plain.invalid"}});doc.MarkConnected("A2");
        var projected=SSHCatalog.Project(doc,7);Check(projected.Entries.Length==2&&projected.Groups.Length==2,"secret-free catalog projects host and group organization");Check(!JsonSerializer.Serialize(projected).Contains("PUBLIC-SECRET"),"list projection contains no saved password");
        Check(SSHCatalog.Filter(projected.Entries,"中文 linux").Single().Alias=="A2","AND search covers Unicode names and tags");Check(SSHCatalog.Filter(projected.Entries,"",group:parent,groups:projected.Groups).Single().Alias=="A2","group filter includes descendants by stable ID");Check(SSHCatalog.Filter(projected.Entries,"","ungrouped").Single().Alias=="plain","ungrouped filter is explicit");Check(SSHCatalog.Filter(projected.Entries,"","recent").Single().Alias=="A2","recent uses recorded successful connections");Check(SSHCatalog.Filter(projected.Entries,"","favorites").Single().Favorite,"favorite filter preserves metadata");
        string home=Path.Combine(root,"home"),config=Path.Combine(home,".ssh","config");Directory.CreateDirectory(Path.GetDirectoryName(config)!);File.WriteAllText(config,"Host A2 second\n HostName external.invalid\n PreferredAuthentications password\nHost native\n RemoteCommand unsupported\nHost *.wild\n HostName wild.invalid\n");string before=File.ReadAllText(config);
        var external=SSHCatalog.ReadExternal(home,Path.Combine(root,"no-system-config"));var merged=projected.Entries.Concat(external.Entries).ToArray();Check(merged.Count(r=>r.Alias=="A2")==2&&merged.Where(r=>r.Alias=="A2").Select(r=>r.Id).Distinct().Count()==2,"same alias from vault and external config remains distinct");Check(external.Entries.Single(r=>r.Alias=="A2") is{Managed:false,Unavailable:null},"supported external connection does not depend on a vault");Check(external.Entries.Single(r=>r.Alias=="native").Unavailable!=null,"unsupported semantics explicitly require native SSH");Check(external.Notice!=null&&!external.Entries.Any(r=>r.Alias.Contains('*')),"wildcards do not become fabricated concrete connections");Check(SSHCatalog.Filter(merged,"",source:"openssh").All(r=>!r.Managed),"source filter cannot substitute same-name vault entries");Check(File.ReadAllText(config)==before,"external discovery does not modify configuration");
        File.AppendAllText(config,"Match exec definitely-not-executed\n HostName bad.invalid\n");Check(SSHCatalog.ReadExternal(home,Path.Combine(root,"no-system")).Entries.All(r=>r.Unavailable!=null),"Match exec remains unexecuted native-only configuration");
        using(var vault=new SSHVaultService(new AppPaths(Path.Combine(root,"vault"))))
        {
            const string password="PUBLIC-UX3-VAULT-PASSWORD";await vault.CreateAsync(password);await vault.EditAsync(d=>d.Upsert(new(){Connection=new(){Alias="one",Hostname="one.invalid"}}));var snapshot=await vault.CatalogAsync();
            await vault.EditCatalogAsync(snapshot,d=>d.AddGroup("first"));bool rejected=false;try{await vault.EditCatalogAsync(snapshot,d=>d.AddGroup("stale"));}catch(InvalidOperationException){rejected=true;}Check(rejected&&(await vault.CatalogAsync()).Groups.Length==1,"stale edits cannot change a newer catalog");
            var unlocked=await vault.CatalogAsync();await vault.LockAsync();await vault.UnlockAsync(password);rejected=false;try{await vault.EditCatalogAsync(unlocked,d=>d.AddGroup("old-epoch"));}catch(OperationCanceledException){rejected=true;}Check(rejected&&(await vault.CatalogAsync()).Groups.Length==1,"lock and re-unlock invalidate an old editor");
        }
        Console.WriteLine($"PASS UX3a {count} checks");
    }
}
