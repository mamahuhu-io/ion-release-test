using System.Text.Json.Nodes;
using Ion.Platform;

static partial class SyncChecks
{
    sealed class OfflineTransport : IDAVTransport
    {
        public Task<DAVResponse> Send(HttpRequestMessage r,int limit,CancellationToken t)=>throw new SyncFailure("offline");public void Dispose(){}
    }
    sealed class ChangedSnapshotTransport(int port,byte[] replacement) : IDAVTransport
    {
        readonly LoopbackTransport inner=new(port);
        public async Task<DAVResponse> Send(HttpRequestMessage request,int limit,CancellationToken token)
        {bool vault=request.Method==HttpMethod.Get && request.RequestUri!.AbsolutePath.EndsWith("personal-vault.enc",StringComparison.Ordinal);var r=await inner.Send(request,limit,token);return vault && r.Status==200?r with{Body=replacement}:r;}
        public void Dispose()=>inner.Dispose();
    }
    sealed class RateTransport : IDAVTransport
    {
        internal int Calls;
        public Task<DAVResponse> Send(HttpRequestMessage r,int limit,CancellationToken t){Calls++;return Task.FromResult(new DAVResponse(429,[],new(){["retry-after"]="7"}));}public void Dispose(){}
    }
    sealed class BlockingTransport : IDAVTransport
    {
        internal readonly TaskCompletionSource Entered=new(TaskCreationOptions.RunContinuationsAsynchronously);
        public async Task<DAVResponse> Send(HttpRequestMessage r,int limit,CancellationToken t){Entered.TrySetResult();await Task.Delay(Timeout.Infinite,t);throw new Exception("Unreachable");}public void Dispose(){}
    }
    static JsonObject WebDAVCredentialsData(byte[] bytes)=>SSHSyncCodec.Parse(bytes);
    internal static WebDAVClient WorkflowClient(int port,WebDAVProfile p,string password)=>new(p,password,new LoopbackTransport(port));
    static SSHHost Host(string alias)=>new(){Connection=new(){Alias=alias,Hostname="public.invalid",User="fixture"},Authentication="password",Password="PUBLIC-LOCAL-ONLY"};
    static async Task Configure(SSHVaultService vault,WebDAVProfile profile)
    {using var review=await vault.ReviewSyncTargetAsync(profile,"synthetic-password");await vault.ApplySyncTargetAsync(review,true);}
    public static async Task Workflow(int port,string path)
    {
        checks=0;if(Directory.Exists(path))throw new IOException("Use fresh isolated test directory.");Directory.CreateDirectory(path);
        var profile=Profile("workflow-"+Guid.NewGuid());
        var a=new SSHVaultService(new AppPaths(Path.Combine(path,"a")));using var b=new SSHVaultService(new AppPaths(Path.Combine(path,"b")));
        a.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);b.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);
        await a.CreateAsync("PUBLIC-sync-password");await a.EditAsync(d=>d.Upsert(Host("alpha")));await Configure(a,profile);await a.EnableSyncAsync();await a.SynchronizeAsync();Check((await a.SyncStatusAsync()).Enabled,"create linked vault");
        byte[] noOp=await a.BackupAsync();await a.SynchronizeAsync();byte[] afterNoOp=await a.BackupAsync();Check(noOp.SequenceEqual(afterNoOp),"no-op sync does not rotate ciphertext or backup");
        await b.CreateAsync("PUBLIC-local-password");await b.EditAsync(d=>d.Upsert(Host("beta")));await Configure(b,profile);
        using(var join=await b.PreviewSyncJoinAsync("PUBLIC-sync-password")){Check(join.Hosts==2,"join preview merges existing local records without mutation");Check((await b.SnapshotAsync()).Hosts.Length==1,"preview retains original local vault");await b.ConfirmSyncJoinAsync(join);}
        await b.SynchronizeAsync();await a.SynchronizeAsync();Check((await a.SnapshotAsync()).Hosts.Length==2,"second-device edits propagate");
        await a.EditAsync(d=>d.Upsert(Host("alpha"),"A changed"));await b.EditAsync(d=>d.Upsert(Host("alpha"),"B changed"));await a.SynchronizeAsync();var conflict=(await b.SynchronizeAsync()).Conflicts;Check(conflict?.Items.Length==1,"concurrent edits require explicit choice");
        using(var remoteClient=WorkflowClient(port,profile,"synthetic-password"))
        {
            var snapshot=await remoteClient.FetchAsync();var e=SSHVaultCrypto.Decode(snapshot!.Bytes.Span);using var k=SSHVaultCrypto.Unlock(e,"PUBLIC-sync-password");var doc=SSHSyncCodec.Parse(SSHVaultCrypto.OpenSync(e,k));var first=doc["entries"]!.AsObject().First();first.Value!["revision"]=Guid.NewGuid().ToString().ToUpperInvariant();byte[] bytes=SSHVaultCrypto.Encode(SSHVaultCrypto.SealSync(e,k,SSHSyncCodec.Canonical(doc)));
            b.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,new ChangedSnapshotTransport(port,bytes));await Reject(()=>b.SynchronizeAsync(conflict,conflict!.Items.ToDictionary(id=>id,_=>false)),"remote ciphertext changed under reused ETag invalidates choice");b.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);
        }
        await b.EditAsync(d=>d.Upsert(Host("beta"),"invalidate"));await Reject(()=>b.SynchronizeAsync(conflict,conflict!.Items.ToDictionary(id=>id,_=>true)),"stale conflict review");conflict=(await b.SynchronizeAsync()).Conflicts;await b.SynchronizeAsync(conflict,conflict!.Items.ToDictionary(id=>id,_=>false));Check(SSHSyncCodec.Text((await b.SnapshotAsync()).Catalog["hosts"]!.AsArray().Single(n=>SSHSyncCodec.Text(n!["alias"])=="alpha")!["displayName"])=="A changed","explicit remote conflict choice");
        await a.EditAsync(d=>d.Remove("alpha"));await a.SynchronizeAsync();await b.SynchronizeAsync();Check(!(await b.SnapshotAsync()).Hosts.Any(h=>h.Connection.Alias=="alpha"),"durable remote deletion applies");var deleted=await b.DeletedSyncItemsAsync();Check(deleted.Length==1,"deleted item remains recoverable");await b.RestoreDeletedSyncItemAsync(deleted.Single());await b.SynchronizeAsync();await a.SynchronizeAsync();Check((await a.SnapshotAsync()).Hosts.Any(h=>h.Connection.Alias=="alpha"),"explicit deletion restore propagates");
        await a.ChangePasswordAsync("PUBLIC-rotated-password");await a.SynchronizeAsync();await b.SynchronizeAsync();await b.LockAsync();await Reject(()=>b.UnlockAsync("PUBLIC-sync-password"),"old password after remote rotation");await b.UnlockAsync("PUBLIC-rotated-password");Check(b.IsUnlocked,"remote password header adopted with same DEK");File.WriteAllBytes(Path.Combine(path,"synced-payload.json"),(await b.SnapshotAsync()).Encode());
        await a.ChangePasswordAsync("PUBLIC-password-local-A");await b.ChangePasswordAsync("PUBLIC-password-local-B");await a.SynchronizeAsync();var passwords=(await b.SynchronizeAsync()).Conflicts;Check(passwords?.Items.Contains("$password")==true,"concurrent password changes need explicit choice");await b.SynchronizeAsync(passwords,passwords!.Items.ToDictionary(id=>id,_=>false));
        // Persist a real remotely committed write whose HTTP response is lost.
        var drop=Profile("drop-after-save");await a.DisableSyncAsync();using(var switchToDrop=await a.ReviewSyncTargetAsync(drop,"synthetic-password")){await a.ApplySyncTargetAsync(switchToDrop,true);}await a.EnableSyncAsync();await Reject(()=>a.SynchronizeAsync(),"lost write response leaves pending");Check((await a.SyncStatusAsync()).Pending,"pending persisted before uncertain save");
        a.Dispose();a=new SSHVaultService(new AppPaths(Path.Combine(path,"a")));a.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);await a.UnlockAsync("PUBLIC-password-local-A");Check((await a.SyncStatusAsync()).Pending,"actual service restart retains pending and DPAPI credential");await a.EditAsync(d=>d.Upsert(Host("later-offline")));
        try { await a.SynchronizeAsync(); throw new Exception("Retained lock did not block the next write"); }
        catch(SyncFailure e) when(e.Code=="write_locked"){Check((await a.SyncStatusAsync()).Pending,"retained lock preserves pending and later local edit");}
        // The disposable fixture has finished the original write. Its test-only
        // administrator clears the retained collection lock before retrying.
        using(var transport=new LoopbackTransport(port))
        using(var request=new HttpRequestMessage(new HttpMethod("IONTESTUNLOCK"),drop.Target().Folder))
        {
            request.Headers.TryAddWithoutValidation("Authorization","Basic "+Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes("fixture:synthetic-password")));
            Check((await transport.Send(request,4096,default)).Status==204,"fixture administrator clears retained lock");
        }
        var reconciled=await a.SynchronizeAsync();Check(reconciled.Conflicts==null && !(await a.SyncStatusAsync()).Pending,"unknown committed write reconciles with pending after lock/unlock");
        Check((await a.SnapshotAsync()).Hosts.Any(h=>h.Connection.Alias=="later-offline"),"recovery keeps subsequent offline edits");
        await a.DisableSyncAsync();var replacement=Profile("switch-"+Guid.NewGuid());using(var preview=await a.ReviewSyncTargetAsync(replacement,"synthetic-password")){await a.EditAsync(d=>d.Upsert(Host("stale-target")));await Reject(()=>a.ApplySyncTargetAsync(preview,true),"target preview invalidated by local edit");}
        byte[] oldBytes=await a.BackupAsync();await Configure(a,replacement);Check(!(await a.SyncStatusAsync()).Enabled && !(await a.SyncStatusAsync()).Pending,"target switch unlinks but retains all local records");Check(Directory.GetFiles(Path.Combine(path,"a","ssh-vault"),"*.bak").Any(f=>File.ReadAllBytes(f).SequenceEqual(oldBytes)),"target switch retains original encrypted checkpoint");
        using(var c=new WebDAVClient(profile,"synthetic-password",new LoopbackTransport(port)))Check(await c.FetchAsync()!=null,"previous remote vault survives target switching");
        string config=File.ReadAllText(Path.Combine(path,"a","ssh-vault","webdav-target.json"));Check(!config.Contains("synthetic-password") && !config.Contains("PUBLIC-password"),"DPAPI target record contains no plaintext secret");
        await a.EnableSyncAsync();await a.SynchronizeAsync();var linked=await a.SnapshotAsync();await a.DisableSyncAsync();
        // A remote deletion of the entire object must never recreate it automatically.
        using(var client=WorkflowClient(port,replacement,"synthetic-password"))
        {
            using var transport=new LoopbackTransport(port);using var req=new HttpRequestMessage(HttpMethod.Delete,client.Target.Vault);var remote=await client.FetchAsync();req.Headers.TryAddWithoutValidation("Authorization","Basic "+Convert.ToBase64String(System.Text.Encoding.UTF8.GetBytes("fixture:synthetic-password")));req.Headers.TryAddWithoutValidation("If-Match",remote!.ETag);_ = await transport.Send(req,65536,default);
        }
        await a.EnableSyncAsync();await Reject(()=>a.SynchronizeAsync(),"linked remote missing is never recreated");await a.DisableSyncAsync();await a.ForgetSyncLinkAsync();Check((await a.SnapshotAsync()).Root["sync"]==null,"forget local link leaves library intact");
        Check(linked.Hosts.Length>0,"test library retains all records through switch");
        using(var cold=new SSHVaultService(new AppPaths(Path.Combine(path,"cold"))))
        {
            cold.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);await cold.CreateAsync("PUBLIC-cold-password");await Configure(cold,Profile("cold-"+Guid.NewGuid()));await cold.EnableSyncAsync();await cold.SynchronizeAsync();await cold.EditAsync(d=>d.Upsert(Host("offline-edit")));
            byte[] beforeOffline=await cold.BackupAsync();cold.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,new OfflineTransport());await Reject(()=>cold.SynchronizeAsync(),"offline local edit retained");byte[] afterOffline=await cold.BackupAsync();Check(beforeOffline.SequenceEqual(afterOffline),"offline fetch cannot alter local vault");
            cold.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);await cold.SynchronizeAsync();Check(!(await cold.SyncStatusAsync()).Pending,"offline work uploads when connection returns");
            var blocking=new BlockingTransport();cold.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,blocking);var operation=cold.SynchronizeAsync();await blocking.Entered.Task.WaitAsync(TimeSpan.FromSeconds(5));var locking=cold.LockAsync();await Reject(()=>operation,"lock cancels in-flight network request");await locking;Check(!cold.IsUnlocked,"lock clears key after request drains");
            cold.SyncClientFactory=(p,pw)=>WorkflowClient(port,p,pw);await cold.UnlockAsync("PUBLIC-cold-password");await cold.SynchronizeAsync();Check(cold.IsUnlocked,"unlock can continue after network cancellation");
            var rate=new RateTransport();cold.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,rate);await Reject(()=>cold.SynchronizeAsync(),"rate limit retains Retry-After");await cold.TryAutomaticSyncAsync();await Reject(()=>cold.SynchronizeAsync(),"manual retry respects Retry-After");Check(rate.Calls==1,"no extra request during server-requested pause");
            byte[] restoreBytes=await cold.BackupAsync();using(var restore=await cold.PreviewRestoreAsync(restoreBytes,"PUBLIC-cold-password")){await cold.RestoreAsync(restore,restoreBytes);}Check(!(await cold.SyncStatusAsync()).Enabled,"restoring sync-associated backup pauses sync");
        }
        using(var credentials=new WebDAVCredentials(Path.Combine(path,"credential-bound")))
        {credentials.Save(profile,"synthetic-password");Check(credentials.Password()=="synthetic-password","DPAPI round trip");var saved=WebDAVCredentialsData(credentials.Snapshot()!);saved["Profile"]!["Username"]="changed-account";credentials.Restore(System.Text.Json.JsonSerializer.SerializeToUtf8Bytes(saved));await Reject(()=>{_ = credentials.Password();return Task.CompletedTask;},"credential reuse under changed account");}
        a.Dispose();
        Console.WriteLine($"PASS W5c {checks} workflow checks");
    }
}
