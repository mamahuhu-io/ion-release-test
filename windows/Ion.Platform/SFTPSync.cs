using System.Collections.Immutable;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Ion.Platform;

public enum SFTPSyncAction { Directory, CopyNew, Identical, Changed, TargetOnly, Delete, Excluded }
public sealed record SFTPSyncItem(string RelativePath,SFTPSyncAction Action,long Bytes,string Reason="");
public sealed class SFTPSyncPlan
{
    internal SFTPSyncPlan(SFTPBatchPlan batch,string local,string remote,string snapshot,ImmutableArray<SFTPSyncItem> items){Batch=batch;Local=local;Remote=remote;Snapshot=snapshot;Items=items;}
    internal SFTPBatchPlan Batch {get;}
    internal string Local {get;}
    internal string Remote {get;}
    internal string Snapshot {get;}
    internal ImmutableArray<SFTPBatchItem> Deletions {get;init;}=[];
    internal ImmutableDictionary<string,ImmutableArray<SFTPBatchItem>> ComparisonItems {get;init;}=ImmutableDictionary<string,ImmutableArray<SFTPBatchItem>>.Empty;
    public (string Local,string Remote) PathsFor(string relative)
    {
        if(!ComparisonItems.TryGetValue(relative,out var matches))throw new InvalidDataException("Path is not in this synchronization preview.");
        var source=matches[0];var target=matches[^1];
        return Upload?(source.LocalPath,target.RemotePath):(target.LocalPath,source.RemotePath);
    }
    public bool CanPreview(string relative)=>ComparisonItems.TryGetValue(relative,out var matches)&&matches.All(i=>!i.Directory&&!i.Excluded&&i.Size<=SSHSession.MaximumPreviewBytes);
    public SFTPSyncOptions Options {get;init;}=new(ComparesContents:true,IncludesHidden:true);
    public int DeletionCount=>Deletions.Length;
    public int ChangeCount=>Items.Count(i=>i.Action is SFTPSyncAction.CopyNew or SFTPSyncAction.Changed or SFTPSyncAction.Delete || i.Action==SFTPSyncAction.Directory&&i.Reason=="Create directory");
    public bool Upload=>Batch.Upload;
    public ImmutableArray<SFTPSyncItem> Items {get;}
}

[SupportedOSPlatform("windows")]
public sealed partial class SSHSession
{
    // Explicit one-way plans. Replacement and mirror deletion require caller decisions.
    public async Task<SFTPSyncPlan> PlanSyncAsync(bool upload,string local,string remote,CancellationToken token=default,IProgress<SFTPScanProgress>? progress=null,SFTPSyncOptions? options=null)
    {
        options??=new(IncludesHidden:true,ComparesContents:true);var exclusions=options.ParseExclusions();
        using var deadline=CancellationTokenSource.CreateLinkedTokenSource(token);deadline.CancelAfter(TimeSpan.FromHours(24));token=deadline.Token;
        bool ScanIncluded(string localPath,string remotePath)
        {
            string key=Path.GetRelativePath(local,localPath).Normalize(NormalizationForm.FormC);
            if(!options.Includes(key,exclusions))return false;
            if(options.IncludesHidden||key==".")return true;
            for(string? path=localPath;path!=null&&!path.Equals(local,StringComparison.OrdinalIgnoreCase);path=Path.GetDirectoryName(path))
                if((File.Exists(path)||Directory.Exists(path))&&(File.GetAttributes(path)&FileAttributes.Hidden)!=0)return false;
            return true;
        }
        var source=await PlanBatchAsync(upload,[new(local,remote)],token,progress,ScanIncluded).ConfigureAwait(false);
        if(!source.Items[0].Directory)throw new InvalidDataException("Synchronization requires a directory source.");
        local=source.Items[0].LocalPath;remote=source.Items[0].RemotePath;
        bool exists=upload?await InspectPathAsync(remote,token).ConfigureAwait(false)!=null:Directory.Exists(local)||File.Exists(local);
        var target=exists?await PlanBatchAsync(!upload,[new(local,remote)],token,progress,ScanIncluded).ConfigureAwait(false):null;
        if(target!=null && !target.Items[0].Directory)throw new InvalidDataException("Synchronization target must be a directory.");
        var targetByPath=target?.Items.ToDictionary(Key,StringComparer.OrdinalIgnoreCase)??new Dictionary<string,SFTPBatchItem>(StringComparer.OrdinalIgnoreCase);
        var sourceKeys=source.Items.Select(Key).ToHashSet(StringComparer.OrdinalIgnoreCase);
        var items=ImmutableArray.CreateBuilder<SFTPSyncItem>();var bound=ImmutableArray.CreateBuilder<SFTPBatchItem>();
        bool Included(SFTPBatchItem item)=>!item.Excluded&&ScanIncluded(item.LocalPath,item.RemotePath);
        var fingerprints=new List<string>();var deletions=ImmutableArray.CreateBuilder<SFTPBatchItem>();
        foreach(var item in source.Items)
        {
            token.ThrowIfCancellationRequested();progress?.Report(new(items.Count,source.Bytes,SFTPEntry.DisplayText(upload?item.LocalPath:item.RemotePath)));string key=Key(item);targetByPath.TryGetValue(key,out var other);
            if(other!=null && Path.GetRelativePath(local,item.LocalPath)!=Path.GetRelativePath(local,other.LocalPath))throw new InvalidDataException("Source/target names differ in case or Unicode normalization; resolve naming explicitly before synchronization.");
            bool included=Included(item);
            if(included&&!options.IncludesHidden&&(File.Exists(item.LocalPath)||Directory.Exists(item.LocalPath))&&(File.GetAttributes(item.LocalPath)&FileAttributes.Hidden)!=0)included=false;
            if(!included){items.Add(new(key,SFTPSyncAction.Excluded,item.Size,"Excluded by synchronization options"));continue;}
            if(item.Directory){bound.Add(item);items.Add(new(key,SFTPSyncAction.Directory,0,other==null?"Create directory":"Existing directory"));continue;}
            string? sha=options.ComparesContents?await Fingerprint(upload,item,token).ConfigureAwait(false):null;
            string? targetSHA=other==null||!options.ComparesContents?null:await Fingerprint(!upload,other,token).ConfigureAwait(false);
            long Seconds(bool isLocal,long modified)=>isLocal?new DateTimeOffset(new DateTime(modified,DateTimeKind.Utc)).ToUnixTimeSeconds():modified;
            bool identical=other!=null&&(options.ComparesContents?sha==targetSHA:item.Size==other.Size&&Seconds(upload,item.Modified)==Seconds(!upload,other.Modified));
            bound.Add(item with {SHA256=sha,SkipIdentical=identical,RequireAbsent=other==null,ExpectedDestination=other==null||identical?null:await DestinationAsync(upload,item.LocalPath,item.RemotePath,token).ConfigureAwait(false)});
            items.Add(new(key,other==null?SFTPSyncAction.CopyNew:identical?SFTPSyncAction.Identical:SFTPSyncAction.Changed,item.Size,other==null?"Missing from target":identical?"Same comparison result":"Source and target differ"));
            fingerprints.Add(key+"\0"+sha+"\0"+targetSHA);
        }
        foreach(var item in target?.Items??[])
        {
            string key=Key(item);if(sourceKeys.Contains(key))continue;
            bool included=Included(item);
            // A retained descendant protects its ancestor; never recursively delete.
            bool protectedChild=item.Directory&&(target?.Items??[]).Any(child=>Key(child).StartsWith(key+Path.DirectorySeparatorChar,StringComparison.OrdinalIgnoreCase)&&!Included(child));
            if(!options.IncludesHidden&&(File.Exists(item.LocalPath)||Directory.Exists(item.LocalPath))&&(File.GetAttributes(item.LocalPath)&FileAttributes.Hidden)!=0)included=false;
            if(!included){items.Add(new(key,SFTPSyncAction.Excluded,item.Size,"Excluded target retained"));continue;}
            bool delete=options.DeletesTargetOnly&&!protectedChild;
            items.Add(new(key,delete?SFTPSyncAction.Delete:SFTPSyncAction.TargetOnly,item.Size,delete?"Target only; permanently delete":"Target only; retained"));
            if(delete)
            {
                string? digest=!item.Directory&&options.ComparesContents?await Fingerprint(!upload,item,token).ConfigureAwait(false):null;
                deletions.Add(item with{SHA256=digest});fingerprints.Add("DELETE\0"+key+"\0"+digest);
            }
        }
        // Include all directory memberships, file metadata and compared content. Ordering is canonical.
        string snapshot=Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(JsonSerializer.Serialize(new {
            identity=source.Identity,upload,local,remote,options,
            source=source.Items.OrderBy(Key,StringComparer.Ordinal),target=target?.Items.OrderBy(Key,StringComparer.Ordinal),sourceAttributes=source.Items.OrderBy(Key,StringComparer.Ordinal).Select(i=>new{key=Key(i),i.AttributesCode}),targetAttributes=target?.Items.OrderBy(Key,StringComparer.Ordinal).Select(i=>new{key=Key(i),i.AttributesCode}),actions=items.OrderBy(i=>i.RelativePath,StringComparer.Ordinal),
            fingerprints=fingerprints.Order(StringComparer.Ordinal)
        }))));
        return new(new(upload,source.Identity,bound.ToImmutable()){ValidationItems=source.Items,AdditionalOperations=deletions.Count},local,remote,snapshot,items.ToImmutable()){Options=options,Deletions=deletions.ToImmutable(),ComparisonItems=source.Items.Concat(target?.Items??[]).GroupBy(Key).ToImmutableDictionary(g=>g.Key,g=>g.ToImmutableArray())};
        string Key(SFTPBatchItem item)=>Path.GetRelativePath(local,item.LocalPath).Normalize(NormalizationForm.FormC);
    }
    async Task<string> Fingerprint(bool local,SFTPBatchItem item,CancellationToken token)
    {
        if(!local)return (await ReadRemoteAsync(item.RemotePath,1024L*1024*1024*1024,false,token).ConfigureAwait(false)).SHA256;
        using var file=new SFTPLocalFile(item.LocalPath);file.OpenSource();
        if(file.File!.Length!=item.Size || File.GetLastWriteTimeUtc(item.LocalPath).Ticks!=item.Modified)throw new IOException("Local source changed during synchronization scan.");
        using var hash=IncrementalHash.CreateHash(HashAlgorithmName.SHA256);byte[] buffer=new byte[65536];long bytes=0;
        int count;while((count=await file.File.ReadAsync(buffer,token).ConfigureAwait(false))>0){bytes+=count;if(bytes>item.Size)throw new IOException("Local file grew during scan.");hash.AppendData(buffer,0,count);}
        if(bytes!=item.Size || File.GetLastWriteTimeUtc(item.LocalPath).Ticks!=item.Modified)throw new IOException("Local source changed during synchronization scan.");
        return Convert.ToHexString(hash.GetHashAndReset());
    }
    public async Task<SFTPBatchResult> ExecuteSyncAsync(SFTPSyncPlan plan,SFTPConflictChoice choice,string journalDirectory,IProgress<SFTPBatchProgress>? progress=null,Action<SFTPTransfer>? observe=null,CancellationToken token=default,bool deletionConfirmed=false)
    {
        if(plan.DeletionCount>0&&!deletionConfirmed)throw new InvalidOperationException("Mirror deletions require explicit confirmation.");
        if(!Enum.IsDefined(choice))throw new ArgumentOutOfRangeException(nameof(choice));
        if(plan.Batch.Identity!=TransferIdentity())throw new IOException("Synchronization plan belongs to another verified endpoint.");
        // A stale preview must not become a different write plan. Recheck before any write.
        var current=await PlanSyncAsync(plan.Upload,plan.Local,plan.Remote,token,options:plan.Options).ConfigureAwait(false);
        if(current.Snapshot!=plan.Snapshot)throw new IOException("Source/target changed since synchronization preview; build a new plan.");
        if(choice==SFTPConflictChoice.Stop && plan.Items.Any(i=>i.Action==SFTPSyncAction.Changed))throw new IOException("Synchronization has changed files; choose skip or keep both.");
        // Identical files are deliberately skipped even in stop mode.
        var batch=new SFTPBatchPlan(plan.Upload,plan.Batch.Identity,plan.Batch.Items.Select(i=>i.SkipIdentical?i with {Conflict=false}:i).ToImmutableArray()){ValidationItems=plan.Batch.ValidationItems};
        var result=await ExecuteBatchAsync(batch,choice,journalDirectory,progress,observe,token).ConfigureAwait(false);
        int deleted=0;
        foreach(var item in plan.Deletions.OrderByDescending(i=>i.LocalPath.Count(c=>c=='\\')))
        {
            token.ThrowIfCancellationRequested();
            // Revalidate each explicit target immediately before non-recursive deletion.
            if(plan.Upload)
            {
                if(item.SHA256!=null&&await Fingerprint(false,item,token).ConfigureAwait(false)!=item.SHA256)throw new IOException("Mirror target content changed; preview again.");
                var entry=await InspectPathAsync(item.RemotePath,token).ConfigureAwait(false)??throw new IOException("Mirror target disappeared; preview again.");
                if(entry.IsSymbolicLink||entry.IsDirectory!=item.Directory||entry.Permissions!=item.AttributesCode||!item.Directory&&(entry.Size!=(ulong)item.Size||entry.ModifiedUnixSeconds!=(ulong)item.Modified))throw new IOException("Mirror target changed; preview again.");
                if(item.Directory&&(await ListDirectoryAsync(item.RemotePath,token).ConfigureAwait(false)).Entries.Length!=0)throw new IOException("Mirror directory is no longer empty; preview again.");
                await DeleteEntryAsync(SFTPPath.Parent(item.RemotePath),entry with{Name=item.RemotePath.Split('/').Last()},token).ConfigureAwait(false);
            }
            else SFTPLocalFile.DeleteChecked(item.LocalPath,item.Directory,item.Size,item.Modified,item.SHA256,item.AttributesCode);
            deleted++;progress?.Report(new(result.Completed+deleted,result.Skipped,plan.Batch.Items.Length+plan.DeletionCount,SFTPEntry.DisplayText(plan.Upload?item.RemotePath:item.LocalPath)));
        }
        return result with{Completed=result.Completed+deleted};
    }
}
