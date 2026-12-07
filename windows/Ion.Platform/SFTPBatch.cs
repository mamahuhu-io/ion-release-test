using System.Collections.Immutable;
using System.Runtime.Versioning;

namespace Ion.Platform;

public enum SFTPConflictChoice { Stop, Skip, KeepBoth, Replace, Ask }
public sealed record SFTPBatchSelection(string LocalPath,string RemotePath);
public sealed record SFTPBatchItem(string LocalPath,string RemotePath,bool Directory,long Size,long Modified,bool Conflict)
{
    internal string? SHA256 {get;init;}
    internal bool SkipIdentical {get;init;}
    internal bool RequireAbsent {get;init;}
    internal bool Excluded {get;init;}
    internal uint? AttributesCode {get;init;}
    internal SFTPDestinationSnapshot? ExpectedDestination {get;init;}
}
public sealed class SFTPBatchPlan
{
    internal SFTPBatchPlan(bool upload,string identity,ImmutableArray<SFTPBatchItem> items){Upload=upload;Identity=identity;Items=items;}
    internal string Identity {get;}
    public bool Upload {get;}
    public ImmutableArray<SFTPBatchItem> Items {get;}
    internal ImmutableArray<SFTPBatchItem> ValidationItems {get;init;}
    internal int AdditionalOperations {get;init;}
    public int Conflicts=>Items.Count(i=>i.Conflict);
    public long Bytes=>Items.Where(i=>!i.Directory).Sum(i=>i.Size);
}
public sealed record SFTPScanProgress(int Objects,long Bytes,string Current);
public sealed record SFTPBatchProgress(int Completed,int Skipped,int Total,string Current);
public sealed record SFTPBatchResult(int Completed,int Skipped);

[SupportedOSPlatform("windows")]
public sealed partial class SSHSession
{
    // The batch controller never calls native code. All remote IO goes through the owner worker.
    public async Task<SFTPBatchPlan> PlanBatchAsync(bool upload,IReadOnlyList<SFTPBatchSelection> selections,CancellationToken token=default,IProgress<SFTPScanProgress>? progress=null,Func<string,string,bool>? include=null)
    {
        if(selections.Count is <1 or >64)throw new InvalidDataException("Select 1–64 explicit source/target pairs.");
        await Ready.WaitAsync(token).ConfigureAwait(false);
        var items=new List<SFTPBatchItem>();var destinations=new HashSet<string>(StringComparer.OrdinalIgnoreCase);long total=0,nameBytes=0;
        foreach(var selection in selections)await Scan(selection.LocalPath,selection.RemotePath,0).ConfigureAwait(false);
        return new(upload,TransferIdentity(),items.ToImmutableArray());
        async Task Scan(string localPath,string remotePath,int depth)
        {
            token.ThrowIfCancellationRequested();
            if(include!=null&&!include(localPath,remotePath))
            {
                if(items.Count>=2048)throw new InvalidDataException("Batch exceeds 2048 objects.");
                items.Add(new(localPath,remotePath,false,0,0,false){Excluded=true});progress?.Report(new(items.Count,total,SFTPEntry.DisplayText(upload?localPath:remotePath)));return;
            }
            localPath=SFTPLocalFile.Validate(localPath);ValidateRemoteTransferPath(remotePath);
            if(depth>16 || items.Count>=2048)throw new InvalidDataException("Batch exceeds depth 16 or 2048 objects; nothing was written.");
            nameBytes+=System.Text.Encoding.UTF8.GetByteCount(localPath)+SFTPPath.Encode(remotePath).Length;
            if(nameBytes>2*1024*1024)throw new InvalidDataException("Batch path data exceeds 2 MiB.");
            string target=upload?remotePath:localPath;
            if(!destinations.Add(target.Normalize(System.Text.NormalizationForm.FormC)))throw new InvalidDataException("Duplicate, case-insensitive or Unicode-normalized destination collision: "+SFTPEntry.DisplayName(target));
            bool directory;long size,modified;uint? attributesCode;
            if(upload)
            {
                using var parent=new SFTPLocalFile(localPath);
                var attrs=File.GetAttributes(localPath);attributesCode=(uint)attrs;
                if((attrs&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Links/reparse points are not followed in batch plans.");
                directory=(attrs&FileAttributes.Directory)!=0;
                if(directory){using var held=SFTPLocalFile.GuardDirectory(localPath);size=0;modified=Directory.GetLastWriteTimeUtc(localPath).Ticks;}
                else{parent.OpenSource();size=parent.File!.Length;modified=File.GetLastWriteTimeUtc(localPath).Ticks;}
            }
            else
            {
                await CheckRemoteParents(remotePath,token).ConfigureAwait(false);
                var source=await InspectPathAsync(remotePath,token).ConfigureAwait(false)??throw new IOException("Remote source disappeared.");
                if(source.IsSymbolicLink || source.Permissions==null || !source.IsDirectory && (source.Permissions.Value&0xf000)!=0x8000 || source.Size==null || source.ModifiedUnixSeconds==null)throw new InvalidDataException("Remote source needs regular-file/directory metadata; links are not followed.");
                attributesCode=source.Permissions;directory=source.IsDirectory;size=directory?0:checked((long)source.Size.Value);modified=checked((long)source.ModifiedUnixSeconds.Value);
            }
            total=checked(total+size);if(total>1024L*1024*1024*1024)throw new InvalidDataException("Batch exceeds 1 TiB.");
            SFTPEntry? remoteTarget=upload?await InspectPathAsync(remotePath,token).ConfigureAwait(false):null;
            bool exists=upload?remoteTarget!=null:File.Exists(localPath)||Directory.Exists(localPath);
            if(exists)
            {
                bool targetDirectory;
                if(upload){if(remoteTarget!.IsSymbolicLink)throw new IOException("Destination is a link.");targetDirectory=remoteTarget.IsDirectory;}
                else{using var guard=new SFTPLocalFile(localPath);var a=File.GetAttributes(localPath);if((a&FileAttributes.ReparsePoint)!=0)throw new IOException("Destination is a reparse point.");targetDirectory=(a&FileAttributes.Directory)!=0;}
                if(directory!=targetDirectory)throw new IOException("File/directory destination conflict; select another destination root.");
            }
            items.Add(new(localPath,remotePath,directory,size,modified,exists&&!directory){AttributesCode=attributesCode});progress?.Report(new(items.Count,total,SFTPEntry.DisplayText(upload?localPath:remotePath)));
            if(!directory)return;
            if(upload)
            {
                using var held=SFTPLocalFile.GuardDirectory(localPath);
                foreach(var child in Directory.EnumerateFileSystemEntries(localPath))await Scan(child,SFTPPath.Join(remotePath,Path.GetFileName(child)),depth+1).ConfigureAwait(false);
            }
            else
            {
                var listing=await ListDirectoryAsync(remotePath,token).ConfigureAwait(false);
                if(listing.Path!=remotePath)throw new IOException("Remote source resolved through an alias/link; select its explicit canonical path.");
                foreach(var child in listing.Entries)await Scan(Path.Combine(localPath,child.Name),SFTPPath.Join(remotePath,child.Name),depth+1).ConfigureAwait(false);
            }
        }
    }
    async Task CheckRemoteParents(string path,CancellationToken token,bool allowMissing=false)
    {
        var parts=path.Split('/',StringSplitOptions.RemoveEmptyEntries);string parent="";
        foreach(string part in parts.SkipLast(1))
        {
            parent+="/"+part;var entry=await InspectPathAsync(parent,token).ConfigureAwait(false);
            if(entry==null && allowMissing)return;
            if(entry is not {IsDirectory:true,IsSymbolicLink:false})throw new IOException("Remote parent is missing, a link, or not a directory.");
        }
    }
    public async Task<SFTPBatchResult> ExecuteBatchAsync(SFTPBatchPlan plan,SFTPConflictChoice choice,string journalDirectory,IProgress<SFTPBatchProgress>? progress=null,Action<SFTPTransfer>? observe=null,CancellationToken token=default,Func<SFTPBatchItem,CancellationToken,Task<SFTPConflictChoice>>? resolve=null)
    {
        if(!Enum.IsDefined(choice))throw new ArgumentOutOfRangeException(nameof(choice));
        await Ready.WaitAsync(token).ConfigureAwait(false);
        if(plan.Identity!=TransferIdentity())throw new IOException("Batch belongs to another verified SSH endpoint.");
        // Validate every scanned source before the first write; each transfer then checks again.
        var validation=plan.ValidationItems.IsDefault?plan.Items:plan.ValidationItems;
        foreach(var item in validation)
        {
            token.ThrowIfCancellationRequested();if(item.Excluded)continue;
            if(plan.Upload)
            {
                using var guard=item.Directory?SFTPLocalFile.GuardDirectory(item.LocalPath):new SFTPLocalFile(item.LocalPath);
                if(!item.Directory)guard.OpenSource();
                if(item.AttributesCode!=null&&(uint)File.GetAttributes(item.LocalPath)!=item.AttributesCode)throw new IOException("Local source attributes changed since scan.");
                if(item.Directory)
                {
                    var expected=validation.Where(i=>i.LocalPath!=item.LocalPath && Path.GetDirectoryName(i.LocalPath)==item.LocalPath).Select(i=>i.LocalPath).ToHashSet(StringComparer.Ordinal);
                    if(!expected.SetEquals(Directory.EnumerateFileSystemEntries(item.LocalPath)))throw new IOException("Local directory membership changed since scan; build a new plan.");
                }
                if((item.Directory?Directory.GetLastWriteTimeUtc(item.LocalPath).Ticks:File.GetLastWriteTimeUtc(item.LocalPath).Ticks)!=item.Modified || !item.Directory && guard.File!.Length!=item.Size)throw new IOException("Local source changed since scan; build a new plan.");
            }
            else
            {
                await CheckRemoteParents(item.RemotePath,token).ConfigureAwait(false);var source=await InspectPathAsync(item.RemotePath,token).ConfigureAwait(false);
                if(source==null || source.IsSymbolicLink || source.IsDirectory!=item.Directory || item.AttributesCode!=null&&source.Permissions!=item.AttributesCode || source.ModifiedUnixSeconds!=(ulong)item.Modified || !item.Directory && source.Size!=(ulong)item.Size)throw new IOException("Remote source changed since scan; build a new plan.");
                if(item.Directory)
                {
                    var expected=validation.Where(i=>i.RemotePath!=item.RemotePath && SFTPPath.Parent(i.RemotePath)==item.RemotePath).Select(i=>i.RemotePath).ToHashSet(StringComparer.Ordinal);
                    var listing=await ListDirectoryAsync(item.RemotePath,token).ConfigureAwait(false);
                    if(listing.Path!=item.RemotePath || !expected.SetEquals(listing.Entries.Select(e=>SFTPPath.Join(item.RemotePath,e.Name))))throw new IOException("Remote directory membership changed since scan; build a new plan.");
                }
            }
        }
        if(choice==SFTPConflictChoice.Stop && plan.Conflicts>0)throw new IOException("Plan has existing targets; select skip or keep both before executing.");
        int completed=0,skipped=0;
        foreach(var item in plan.Items)
        {
            token.ThrowIfCancellationRequested();if(item.Excluded){skipped++;continue;}string local=item.LocalPath,remote=item.RemotePath;
            if(plan.Upload)await CheckRemoteParents(remote,token).ConfigureAwait(false);
            else{using var parent=new SFTPLocalFile(local);}
            if(item.Directory)
            {
                if(plan.Upload)
                {
                    var exists=await InspectPathAsync(remote,token).ConfigureAwait(false);
                    if(exists==null)await CreateRemoteDirectoryAsync(remote,token).ConfigureAwait(false);
                    if(await InspectPathAsync(remote,token).ConfigureAwait(false) is not {IsDirectory:true,IsSymbolicLink:false})throw new IOException("Remote destination directory changed.");
                }
                else{using var parent=new SFTPLocalFile(local);Directory.CreateDirectory(local);using var held=SFTPLocalFile.GuardDirectory(local);}
                continue;
            }
            if(item.SkipIdentical){skipped++;progress?.Report(new(completed,skipped,plan.Items.Length,iName()));continue;}
            bool conflict=plan.Upload?await InspectPathAsync(remote,token).ConfigureAwait(false)!=null:File.Exists(local)||Directory.Exists(local);
            SFTPDestinationSnapshot? replacement=null;
            if(!conflict&&item.ExpectedDestination!=null)throw new IOException("Synchronization target disappeared since preview.");
            if(conflict)
            {
                if(item.RequireAbsent)throw new IOException("A new synchronization destination appeared; preview again.");
                var beforeDestination=await DestinationAsync(plan.Upload,local,remote,token).ConfigureAwait(false);
                if(item.ExpectedDestination!=null&&beforeDestination!=item.ExpectedDestination)throw new IOException("Synchronization target changed since preview.");
                var decision=choice==SFTPConflictChoice.Ask ? await (resolve??throw new InvalidOperationException("Conflict resolver required."))(item,token).ConfigureAwait(false) : choice;
                if(decision==SFTPConflictChoice.Stop)throw new IOException("Target appeared since planning; stopped without overwrite.");
                if(decision==SFTPConflictChoice.Skip){skipped++;progress?.Report(new(completed,skipped,plan.Items.Length,iName()));continue;}
                if(decision==SFTPConflictChoice.Replace){replacement=await DestinationAsync(plan.Upload,local,remote,token).ConfigureAwait(false)??throw new IOException("Destination changed after conflict decision.");if(replacement!=beforeDestination)throw new IOException("Destination changed while awaiting a decision; submit and review again.");}
                else if(decision==SFTPConflictChoice.KeepBoth){string suffix=".ion-copy-"+Guid.NewGuid().ToString("N");if(plan.Upload)remote+=suffix;else local+=suffix;}
                else throw new InvalidOperationException("Choose replace, skip or keep both.");
            }
            progress?.Report(new(completed,skipped,plan.Items.Length,iName()));
            var transfer=await TransferCheckedAsync(plan.Upload,local,remote,journalDirectory,token,item,replacement).ConfigureAwait(false);observe?.Invoke(transfer);
            await transfer.Result.ConfigureAwait(false);completed++;progress?.Report(new(completed,skipped,plan.Items.Length,iName()));
            string iName()=>SFTPEntry.DisplayName(plan.Upload?remote:local);
        }
        return new(completed,skipped);
    }
}
