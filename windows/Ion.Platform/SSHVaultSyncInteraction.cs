using System.Security.Cryptography;
using System.Text.Json.Nodes;
namespace Ion.Platform;

public sealed record VaultSyncProgress(string Stage);
public sealed record SyncDeletedItem(string Id,string Title,string Kind);
// Short-lived proof of the selected password/recovery wrapper, never persisted.
public sealed class SyncPasswordChoiceReview
{
    internal readonly SyncConflictReview Review;internal readonly bool Local;internal readonly long Epoch;
    internal SyncPasswordChoiceReview(SyncConflictReview review,bool local,long epoch){Review=review;Local=local;Epoch=epoch;}
}
public sealed partial class SSHVaultService
{
    static void ReportSyncProgress(IProgress<VaultSyncProgress>? observer,string stage){try{observer?.Report(new(stage));}catch{/* A progress observer cannot interrupt a committed transaction. */}}
    public Task<SyncPasswordChoiceReview> ValidateSyncPasswordChoiceAsync(SyncConflictReview review,bool local,string secret,bool recovery=false,CancellationToken token=default)=>SyncSerial(async(epoch,t)=>
    {
        Unlocked();CheckSync(epoch,t,review.Original,review.Target);if(review.Epoch!=epoch||!review.Items.Contains("$password"))throw new SyncFailure("local_changed");
        var profile=Credentials.Current?.Profile??throw new SyncFailure("authentication");using var client=Client(profile,Credentials.Password());var remote=await client.FetchAsync(t).ConfigureAwait(false);
        if(remote==null||remote.ETag!=review.Revision||!CryptographicOperations.FixedTimeEquals(SHA256.HashData(remote.Bytes.Span),review.RemoteDigest))throw new SyncFailure("remote_changed");
        var selected=local?envelope!:SSHVaultCrypto.Decode(remote.Bytes.Span);using var candidate=await Task.Run(()=>recovery?SSHVaultCrypto.Recover(selected,secret):SSHVaultCrypto.Unlock(selected,secret),t).ConfigureAwait(false);
        if(!CryptographicOperations.FixedTimeEquals(candidate.Bytes,key!.Bytes))throw new CryptographicException();CheckSync(epoch,t,review.Original,review.Target);return new SyncPasswordChoiceReview(review,local,epoch);
    },token);
    public Task<SyncDeletedItem[]> DeletedSyncEntriesAsync(CancellationToken token=default)=>Serial(_=>
    {
        Unlocked();var entries=document!.Root["sync"]?["base"]?["entries"] as JsonObject;if(entries==null)return Array.Empty<SyncDeletedItem>();
        return entries.Where(p=>p.Value?["body"]==null&&p.Value?["previous"]!=null).Select(p=>{var body=SSHSyncCodec.Parse(Convert.FromBase64String(SSHSyncCodec.Text(p.Value!["previous"])));bool host=body["connection"]!=null;string title=host?SSHSyncCodec.Text(body["displayName"]):SSHSyncCodec.Text(body["name"]);if(title.Length==0)title=host?SSHSyncCodec.Text(body["connection"]?["alias"]):p.Key;return new SyncDeletedItem(p.Key,title,host?"host":"group");}).ToArray();
    },token);
    public Task RestoreDeletedSyncItemReviewedAsync(SSHVaultSecurityReview review,string id,CancellationToken token=default)=>Serial(epoch=>
    {
        try{CheckReview(review,epoch);}catch(InvalidOperationException){throw new SyncFailure("local_changed");}Unlocked();if(document!.ReadOnly)throw new SyncFailure("unsupported");var copy=document.Clone();RestoreSyncDeleted(copy,id);Persist(copy,envelope!,key!,epoch,token);return true;
    },token);
}
