using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text.Json.Nodes;

namespace Ion.Platform;

public sealed class SyncTargetReview : IDisposable
{
    internal readonly WebDAVProfile Profile;
    internal string Password;
    internal readonly byte[] Original;
    internal readonly byte[]? TargetBytes;
    internal readonly long Epoch;
    internal readonly DAVRemote? Remote;
    public bool RemoteExists=>Remote!=null;
    public bool Relinks {get;}
    public bool HasPending {get;}
    internal SyncTargetReview(WebDAVProfile profile,string password,byte[] original,byte[]? targetBytes,long epoch,DAVRemote? remote,bool relinks,bool pending)
    {Profile=profile;Password=password;Original=original.ToArray();TargetBytes=targetBytes?.ToArray();Epoch=epoch;Remote=remote;Relinks=relinks;HasPending=pending;}
    public void Dispose()=>Password="";
}
public sealed class SyncJoinReview : IDisposable
{
    internal readonly SSHVaultKey Key;
    internal readonly SSHVaultEnvelope Envelope;
    internal readonly SSHDocument Document;
    internal readonly byte[] Original;
    internal readonly byte[] TargetBytes;
    internal readonly DAVRemote Remote;
    internal readonly long Epoch;
    public int Hosts=>Document.Hosts.Length;
    public int Groups=>Document.Groups.Length;
    public int MissingKeys=>Document.Hosts.Count(h=>h.RequiresKeyBinding==true);
    internal SyncJoinReview(SSHVaultKey key,SSHVaultEnvelope envelope,SSHDocument document,byte[] original,byte[] targetBytes,DAVRemote remote,long epoch)
    {Key=key;Envelope=envelope;Document=document;Original=original.ToArray();TargetBytes=targetBytes.ToArray();Remote=remote;Epoch=epoch;}
    public void Dispose()=>Key.Dispose();
}
public sealed record SyncConflictItem(string Id,string Title,string Local,string Remote);
public sealed class SyncConflictReview
{
    internal readonly byte[] Original;
    internal readonly byte[] Target;
    internal readonly string? Revision;
    internal readonly long Epoch;
    internal readonly byte[] RemoteDigest;
    public string[] Items {get;}
    public SyncConflictItem[] Details {get;internal set;}=[];
    internal SyncConflictReview(byte[] original,byte[] target,string? revision,string[] items,ReadOnlyMemory<byte>? remote,long epoch=0){Epoch=epoch;Original=original.ToArray();Target=target.ToArray();Revision=revision;Items=items.ToArray();RemoteDigest=SHA256.HashData(remote.GetValueOrDefault().Span);}
}
public sealed record VaultSyncResult(string Message,SyncConflictReview? Conflicts=null);
public sealed record VaultSyncStatus(WebDAVProfile? Profile,bool Enabled,bool Pending,string? LastSuccess,bool ForeignLink,string? Failure=null,string? FailureCode=null,DateTimeOffset? RetryAt=null);

[SupportedOSPlatform("windows")]
public sealed partial class SSHVaultService
{
    WebDAVCredentials? syncCredentials;
    SyncFailure? automaticFailure;
    DateTimeOffset retryAt;
    public async Task TryAutomaticSyncAsync(CancellationToken token=default)
    {
        if(!IsUnlocked || automaticFailure?.Code is "tls" or "authentication" or "permission" or "quota" or "invalid" or "unsupported" or "target_changed" or "different_vault" or "missing" or "conflicts" or "unsafe_conditions" or "unsafe_create" or "unsafe_replace" || DateTimeOffset.UtcNow<retryAt)return;
        try{var state=await SyncStatusAsync(token).ConfigureAwait(false);if(!state.Enabled || state.ForeignLink)return;var result=await SynchronizeAsync(token:token).ConfigureAwait(false);if(result.Conflicts!=null)automaticFailure=new SyncFailure("conflicts");}
        catch(SyncFailure e){automaticFailure=e;retryAt=DateTimeOffset.UtcNow.AddSeconds(e.RetryAfter??60);}
        catch(OperationCanceledException){}catch(Exception){automaticFailure=new SyncFailure("invalid");}
    }
    internal Func<WebDAVProfile,string,WebDAVClient>? SyncClientFactory; // Tests only; product has no injection path.
    WebDAVCredentials Credentials=>syncCredentials??=new(dataDirectory);
    WebDAVClient Client(WebDAVProfile p,string password)=>SyncClientFactory?.Invoke(p,password) ?? new(p,password);
    async Task<T> SyncSerial<T>(Func<long,CancellationToken,Task<T>> work,CancellationToken token)
    {
        long epoch=Interlocked.Read(ref generation);await gate.WaitAsync(token).ConfigureAwait(false);using var linked=CancellationTokenSource.CreateLinkedTokenSource(token);linked.CancelAfter(TimeSpan.FromMinutes(5));void Cancel()=>linked.Cancel();LockRequested+=Cancel;
        try{Current(epoch,linked.Token);if(DateTimeOffset.UtcNow<retryAt && automaticFailure?.RetryAfter!=null)throw automaticFailure;var result=await work(epoch,linked.Token).ConfigureAwait(false);automaticFailure=null;retryAt=default;return result;}
        catch(SyncFailure e){automaticFailure=e;retryAt=DateTimeOffset.UtcNow.AddSeconds(e.RetryAfter??0);throw;}
        finally{LockRequested-=Cancel;gate.Release();}
    }
    void CheckSync(long epoch,CancellationToken t,byte[] original,byte[]? target=null)
    {
        Current(epoch,t);_ = file.ReadUnchanged();if(!ciphertext.AsSpan().SequenceEqual(original))throw new SyncFailure("local_changed");
        if(target!=null && !(Credentials.Snapshot()?.AsSpan().SequenceEqual(target)??false))throw new SyncFailure("target_changed");
    }
    void Persist(SSHDocument value,SSHVaultEnvelope header,SSHVaultKey raw,long epoch,CancellationToken t)
    {
        value.Validate();byte[] plain=value.Encode();try{var updated=SSHVaultCrypto.SealLocal(header,raw,plain);byte[] bytes=SSHVaultCrypto.Encode(updated);Current(epoch,t);file.Write(bytes);envelope=updated;ciphertext=bytes;document=value;}finally{CryptographicOperations.ZeroMemory(plain);}
    }
    static bool SameRemote(DAVRemote? a,DAVRemote? b)=>(a==null && b==null) || a!=null && b!=null && a.ETag==b.ETag && a.Bytes.Span.SequenceEqual(b.Bytes.Span);
    JsonObject State(WebDAVProfile profile,string account)=>new(){["enabled"]=true,["backend"]=SSHSyncCodec.Provider,["account"]=account,["targetID"]=profile.Id.ToString().ToUpperInvariant(),["base"]=SSHSyncCodec.Empty()};
    void MatchState(JsonObject state,WebDAVProfile profile)
    {SSHSyncCodec.ValidateState(state);if(SSHSyncCodec.UUID(state["targetID"])!=profile.Id.ToString().ToUpperInvariant() || SSHSyncCodec.Text(state["account"])!=profile.Target().Binding)throw new SyncFailure("target_changed");}
    public Task<VaultSyncStatus> SyncStatusAsync(CancellationToken t=default)=>Serial(_=>
    {
        var profile=Credentials.Current?.Profile;var s=document?.Root["sync"] as JsonObject;
        return new VaultSyncStatus(profile,s?["enabled"]?.GetValue<bool>()==true,s?["pending"]!=null,s?["lastSuccess"]?.ToJsonString(),s!=null && !SSHSyncCodec.IsWritable(s),automaticFailure?.Message,automaticFailure?.Code,retryAt>DateTimeOffset.UtcNow?retryAt:null);
    },t);
    public Task<SyncTargetReview> ReviewSyncTargetAsync(WebDAVProfile profile,string password,CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        if(Exists)Unlocked();if(document?.ReadOnly==true)throw new SyncFailure("unsupported");byte[] original=ciphertext.ToArray();byte[]? old=Credentials.Snapshot();using var client=Client(profile,password);
        await client.ProbeAsync(t).ConfigureAwait(false);var remote=await client.FetchAsync(t).ConfigureAwait(false);if(remote!=null)_=SSHVaultCrypto.Decode(remote.Bytes.Span);CheckSync(epoch,t,original);if(!(old??[]).AsSpan().SequenceEqual(Credentials.Snapshot()??[]))throw new SyncFailure("target_changed");
        var state=document?.Root["sync"] as JsonObject;bool relinks=Credentials.Current?.Profile!=profile || state!=null && (SSHSyncCodec.Text(state["account"])!=profile.Target().Binding || SSHSyncCodec.Text(state["targetID"])!=profile.Id.ToString().ToUpperInvariant());
        return new SyncTargetReview(profile,password,original,old,epoch,remote,relinks,state?["pending"]!=null);
    },token);
    public Task ApplySyncTargetAsync(SyncTargetReview review,bool preservePending,CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        if(review.Epoch!=epoch || review.Password.Length==0)throw new SyncFailure("local_changed");if(review.HasPending && review.Relinks && !preservePending)throw new SyncFailure("local_changed");
        CheckSync(epoch,t,review.Original);if(!(Credentials.Snapshot()??[]).AsSpan().SequenceEqual(review.TargetBytes??[]))throw new SyncFailure("target_changed");
        using var client=Client(review.Profile,review.Password);if(!SameRemote(await client.FetchAsync(t).ConfigureAwait(false),review.Remote))throw new SyncFailure("remote_changed");CheckSync(epoch,t,review.Original);
        // VaultFile.Replace preserves the entire old ciphertext, including pending.
        // Selection and link are independent records: any interrupted mismatch is
        // detected by MatchState and cannot upload to a different destination.
        Credentials.Save(review.Profile,review.Password);
        try{if(review.Relinks && document!=null){var copy=document.Clone();copy.Root.Remove("sync");Persist(copy,envelope!,key!,epoch,t);}}
        catch{if(review.TargetBytes!=null)Credentials.Restore(review.TargetBytes);throw;}
        review.Dispose();return true;
    },token);
    public Task EnableSyncAsync(CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        Unlocked();if(document!.ReadOnly)throw new SyncFailure("unsupported");var p=Credentials.Current?.Profile??throw new SyncFailure("authentication");byte[] config=Credentials.Snapshot()!,before=ciphertext.ToArray();using var client=Client(p,Credentials.Password());
        var state=document.Root["sync"] as JsonObject;if(state!=null)MatchState(state,p);var remote=await client.FetchAsync(t).ConfigureAwait(false);
        if(remote!=null){var e=SSHVaultCrypto.Decode(remote.Bytes.Span);if(e.Id!=envelope!.Id)throw new SyncFailure("different_vault");byte[] plain=SSHVaultCrypto.OpenSync(e,key!);try{SSHSyncCodec.Validate(SSHSyncCodec.Parse(plain));}finally{CryptographicOperations.ZeroMemory(plain);}}
        CheckSync(epoch,t,before,config);var copy=document.Clone();var next=state?.DeepClone().AsObject()??State(p,client.Target.Binding);next["enabled"]=true;copy.Root["sync"]=next;Persist(copy,envelope!,key!,epoch,t);return true;
    },token);
    public Task DisableSyncAsync(CancellationToken token=default)=>Serial(epoch=>
    {Unlocked();if(document!.ReadOnly)throw new SyncFailure("unsupported");var copy=document.Clone();if(copy.Root["sync"] is {} state)state["enabled"]=false;Persist(copy,envelope!,key!,epoch,token);return true;},token);
    public Task ForgetSyncLinkAsync(CancellationToken token=default)=>Serial(epoch=>
    {Unlocked();if(document!.ReadOnly || document.Root["sync"]?["enabled"]?.GetValue<bool>()==true)throw new SyncFailure("unsupported");var copy=document.Clone();copy.Root.Remove("sync");Persist(copy,envelope!,key!,epoch,token);return true;},token);
    public Task<VaultSyncResult> SynchronizeAsync(SyncConflictReview? review=null,IReadOnlyDictionary<string,bool>? choices=null,CancellationToken token=default)=>SynchronizeCore(review,choices,null,false,null,token);
    public Task<VaultSyncResult> SynchronizeWithProgressAsync(IProgress<VaultSyncProgress> progress,CancellationToken token=default)=>SynchronizeCore(null,null,null,false,progress,token);
    public Task<VaultSyncResult> ResolveSyncConflictsAsync(SyncConflictReview review,IReadOnlyDictionary<string,bool> choices,SyncPasswordChoiceReview? passwordReview=null,IProgress<VaultSyncProgress>? progress=null,CancellationToken token=default)=>SynchronizeCore(review,choices,passwordReview,true,progress,token);
    Task<VaultSyncResult> SynchronizeCore(SyncConflictReview? review,IReadOnlyDictionary<string,bool>? choices,SyncPasswordChoiceReview? passwordReview,bool requirePasswordReview,IProgress<VaultSyncProgress>? progress,CancellationToken token)=>SyncSerial(async(epoch,t)=>
    {
        if(DateTimeOffset.UtcNow<retryAt && automaticFailure?.RetryAfter!=null)throw automaticFailure;
        Unlocked();var state=document!.Root["sync"]?.DeepClone().AsObject()??throw new SyncFailure("unsupported");if(state["enabled"]?.GetValue<bool>()!=true)throw new SyncFailure("unsupported");
        var profile=Credentials.Current?.Profile??throw new SyncFailure("authentication");MatchState(state,profile);byte[] config=Credentials.Snapshot()!,before=ciphertext.ToArray();using var client=Client(profile,Credentials.Password());
        ReportSyncProgress(progress,"fetch");var remote=await client.FetchAsync(t).ConfigureAwait(false);CheckSync(epoch,t,before,config);ReportSyncProgress(progress,"merge");var local=SSHSyncCodec.Stage(SSHSyncCodec.Project(document),state);var lh=SSHSyncCodec.Header(envelope!);JsonObject rh,rd;
        if(remote!=null)
        {
            var re=SSHVaultCrypto.Decode(remote.Bytes.Span);if(re.Id!=envelope!.Id)throw new SyncFailure("different_vault");byte[] plain=SSHVaultCrypto.OpenSync(re,key!);try{rd=SSHSyncCodec.Parse(plain);SSHSyncCodec.Validate(rd);}finally{CryptographicOperations.ZeroMemory(plain);}rh=SSHSyncCodec.Header(re);
        }
        else {if(state["base"]!["entries"]!.AsObject().Count!=0 || state["header"]!=null)throw new SyncFailure("missing");rd=SSHSyncCodec.Empty();rh=lh;}
        bool reviewed=review!=null && review.Epoch==epoch && review.Original.AsSpan().SequenceEqual(before) && review.Target.AsSpan().SequenceEqual(config) && review.Revision==remote?.ETag && CryptographicOperations.FixedTimeEquals(review.RemoteDigest,SHA256.HashData((remote?.Bytes).GetValueOrDefault().Span));
        if(review!=null && !reviewed)throw new SyncFailure("local_changed");var selected=reviewed?choices:null;
        if(requirePasswordReview && (review==null || choices==null || review.Items.Any(id=>!choices.ContainsKey(id))))throw new SyncFailure("conflicts");
        if(requirePasswordReview && review!.Items.Contains("$password") && (passwordReview==null || !ReferenceEquals(passwordReview.Review,review) || passwordReview.Epoch!=epoch || passwordReview.Local!=choices!["$password"]))throw new SyncFailure("password_review");
        var merged=SSHSyncCodec.Merge(state["base"]!.AsObject(),local,rd,state["pending"] as JsonObject,selected);JsonObject header;bool passwordConflict=false;
        if(JsonNode.DeepEquals(lh,rh) || JsonNode.DeepEquals(state["header"],lh))header=rh;else if(JsonNode.DeepEquals(state["header"],rh))header=lh;else if(selected?.TryGetValue("$password",out bool keep)==true)header=keep?lh:rh;else{header=lh;passwordConflict=true;}
        var conflictIds=merged.Conflicts.Concat(passwordConflict?new[]{"$password"}:[]).ToArray();if(conflictIds.Length>0)
        {
            string Summary(JsonNode? entry)
            {
                if(entry?["body"]==null)return UILanguage.L("删除","Deleted");var body=SSHSyncCodec.Parse(Convert.FromBase64String(SSHSyncCodec.Text(entry["body"])));
                return body["connection"] is {} c ? $"{SSHSyncCodec.Text(c["alias"])} · {SSHSyncCodec.Text(c["user"])}@{SSHSyncCodec.Text(c["hostname"])}:{c["port"]} · {SSHSyncCodec.Text(body["displayName"])} · {SSHSyncCodec.Text(body["authentication"])}" : SSHSyncCodec.Text(body["name"]);
            }
            string Title(string id)
            {
                if(id=="$password")return UILanguage.L("保险库密码冲突","Vault password conflict");var encoded=local["entries"]?[id]?["body"]??rd["entries"]?[id]?["body"]??local["entries"]?[id]?["previous"]??rd["entries"]?[id]?["previous"];if(encoded==null)return id;var body=SSHSyncCodec.Parse(Convert.FromBase64String(SSHSyncCodec.Text(encoded)));string title=SSHSyncCodec.Text(body["displayName"]);if(title.Length==0)title=SSHSyncCodec.Text(body["name"]);if(title.Length==0)title=SSHSyncCodec.Text(body["connection"]?["alias"]);return title.Length>0?title:id;
            }
            var conflicts=new SyncConflictReview(before,config,remote?.ETag,conflictIds,remote?.Bytes,epoch){Details=conflictIds.Select(id=>new SyncConflictItem(id,Title(id),id=="$password"?UILanguage.L("本机密码包装（不显示密码）","Local password wrapper (password hidden)"):Summary(local["entries"]?[id]),id=="$password"?UILanguage.L("远端密码包装（不显示密码）","Remote password wrapper (password hidden)"):Summary(rd["entries"]?[id]))).ToArray()};
            return new VaultSyncResult(UILanguage.L("存在并发修改；选择本机或远端后重试。","Concurrent changes; choose local or remote and retry."),conflicts);
        }
        var applied=SSHSyncCodec.Apply(merged.Document,document);bool upload=remote==null || !JsonNode.DeepEquals(merged.Document,rd) || !JsonNode.DeepEquals(header,rh);var nextEnvelope=SSHSyncCodec.Envelope(header,envelope!);
        if(upload)
        {
            state["pending"]=local.DeepClone();if(!JsonNode.DeepEquals(document.Root["sync"],state)){var pending=document.Clone();pending.Root["sync"]=state.DeepClone();Persist(pending,envelope!,key!,epoch,t);}byte[] staged=ciphertext.ToArray();
            byte[] plain=SSHSyncCodec.Canonical(merged.Document);byte[] bytes;try{bytes=SSHVaultCrypto.Encode(SSHVaultCrypto.SealSync(nextEnvelope,key!,plain));}finally{CryptographicOperations.ZeroMemory(plain);}
            ReportSyncProgress(progress,"upload");await client.SaveAsync(bytes,remote?.Revision,t).ConfigureAwait(false);CheckSync(epoch,t,staged,config);
        }
        ReportSyncProgress(progress,"save");state["base"]=merged.Document.DeepClone();state.Remove("pending");state["header"]=header.DeepClone();
        var previous=document.Root["sync"] as JsonObject;state["lastSuccess"]=previous?["lastSuccess"]?.DeepClone();applied.Root["sync"]=state;
        if(upload || !JsonNode.DeepEquals(applied.Root,document.Root) || !JsonNode.DeepEquals(header,lh))
        {state["lastSuccess"]=(DateTimeOffset.UtcNow-new DateTimeOffset(2001,1,1,0,0,0,TimeSpan.Zero)).TotalSeconds;Persist(applied,nextEnvelope,key!,epoch,t);}
        ReportSyncProgress(progress,"complete");return new VaultSyncResult(UILanguage.L("同步完成；本机和远端已一致。","Sync complete; local and remote are consistent."));
    },token);
    public Task<SyncJoinReview> PreviewSyncJoinAsync(string secret,bool recovery=false,CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        if(Exists)Unlocked();if(document?.ReadOnly==true || document?.Root["sync"]?["enabled"]?.GetValue<bool>()==true)throw new SyncFailure("unsupported");
        var profile=Credentials.Current?.Profile??throw new SyncFailure("authentication");byte[] config=Credentials.Snapshot()!,before=ciphertext.ToArray();using var client=Client(profile,Credentials.Password());var remote=await client.FetchAsync(t).ConfigureAwait(false)??throw new SyncFailure("missing");var e=SSHVaultCrypto.Decode(remote.Bytes.Span);
        var raw=await Task.Run(()=>recovery?SSHVaultCrypto.Recover(e,secret):SSHVaultCrypto.Unlock(e,secret),t).ConfigureAwait(false);
        try
        {
            byte[] plain=SSHVaultCrypto.OpenSync(e,raw);JsonObject rd;try{rd=SSHSyncCodec.Parse(plain);SSHSyncCodec.Validate(rd);}finally{CryptographicOperations.ZeroMemory(plain);}
            var original=document??new SSHDocument();var combined=rd.DeepClone().AsObject();foreach(var p in SSHSyncCodec.Project(original))
            {var existing=combined["entries"]![p.Key];string encoded=Convert.ToBase64String(p.Value);if(existing!=null && SSHSyncCodec.Text(existing["body"])!=encoded)throw new SyncFailure("conflicts");if(existing==null)combined["entries"]![p.Key]=new JsonObject{["revision"]=Guid.NewGuid().ToString().ToUpperInvariant(),["body"]=encoded};}
            var applied=SSHSyncCodec.Apply(combined,original);var state=State(profile,client.Target.Binding);state["base"]=rd.DeepClone();state["header"]=SSHSyncCodec.Header(e);applied.Root["sync"]=state;CheckSync(epoch,t,before,config);return new SyncJoinReview(raw,e,applied,before,config,remote,epoch);
        }catch{raw.Dispose();throw;}
    },token);
    public Task ConfirmSyncJoinAsync(SyncJoinReview review,CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        if(review.Epoch!=epoch)throw new SyncFailure("local_changed");CheckSync(epoch,t,review.Original,review.TargetBytes);var profile=Credentials.Current?.Profile??throw new SyncFailure("authentication");using var client=Client(profile,Credentials.Password());if(!SameRemote(await client.FetchAsync(t).ConfigureAwait(false),review.Remote))throw new SyncFailure("remote_changed");CheckSync(epoch,t,review.Original,review.TargetBytes);
        var retained=new SSHVaultKey(review.Key.Bytes.ToArray());try{Persist(review.Document.Clone(),review.Envelope,retained,epoch,t);key?.Dispose();key=retained;}catch{retained.Dispose();throw;}return true;
    },token);
    public Task<string[]> DeletedSyncItemsAsync(CancellationToken token=default)=>Serial(_=>
    {Unlocked();return (document!.Root["sync"]?["base"]?["entries"] as JsonObject)?.Where(p=>p.Value?["body"]==null && p.Value?["previous"]!=null).Select(p=>p.Key).ToArray()??[];},token);
    public Task RestoreDeletedSyncItemAsync(string id,CancellationToken token=default)=>EditAsync(d=>RestoreSyncDeleted(d,id),token);
    static void RestoreSyncDeleted(SSHDocument d,string id)
    {
        var entry=d.Root["sync"]?["base"]?["entries"]?[id];if(entry?["body"]!=null || entry?["previous"]==null)throw new SyncFailure("invalid");var state=d.Root["sync"]!.DeepClone();var local=SSHSyncCodec.Stage(SSHSyncCodec.Project(d),state.AsObject());local["entries"]![id]=new JsonObject{["revision"]=Guid.NewGuid().ToString().ToUpperInvariant(),["body"]=entry["previous"]!.DeepClone()};var restored=SSHSyncCodec.Apply(local,d);var replacement=restored.Root.DeepClone().AsObject();replacement["sync"]=state;d.Root.Clear();foreach(var p in replacement)d.Root[p.Key]=p.Value?.DeepClone();
    }
}
