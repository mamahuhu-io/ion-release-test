using System.Text;
namespace Ion.Platform;

public sealed record SFTPSyncTextPreview(string? Local,string? Remote,string? LocalSHA256=null,string? RemoteSHA256=null,long? LocalBytes=null,long? RemoteBytes=null);
public sealed partial class SSHSession
{
    public async Task<SFTPSyncTextPreview> PreviewSyncTextAsync(SFTPSyncPlan plan,string relative,CancellationToken token=default)
    {
        if(plan.Batch.Identity!=TransferIdentity())throw new IOException("Synchronization belongs to another connection.");
        var item=plan.Items.Single(i=>i.RelativePath==relative);
        if(!plan.CanPreview(relative))throw new IOException("Choose a small regular text file.");
        var (local,remote)=plan.PathsFor(relative);
        string? localText=null,remoteText=null,localHash=null,remoteHash=null;long? localBytes=null,remoteBytes=null;
        bool expectedLocal=item.Action==SFTPSyncAction.CopyNew?plan.Upload:item.Action is SFTPSyncAction.TargetOnly or SFTPSyncAction.Delete?!plan.Upload:true;
        bool expectedRemote=item.Action==SFTPSyncAction.CopyNew?!plan.Upload:item.Action is SFTPSyncAction.TargetOnly or SFTPSyncAction.Delete?plan.Upload:true;
        bool localExists;try{_=File.GetAttributes(local);localExists=true;}catch(FileNotFoundException){localExists=false;}catch(DirectoryNotFoundException){localExists=false;}
        if(expectedLocal&&!localExists)throw new IOException("Local file disappeared since preview; preview differences again.");
        if(localExists)
        {
            using var file=new SFTPLocalFile(local);file.OpenSource();long size=file.File!.Length,modified=File.GetLastWriteTimeUtc(local).Ticks;
            if(size>MaximumPreviewBytes)throw new IOException("Local preview exceeds size limit.");
            byte[] bytes=new byte[checked((int)size)];await file.File.ReadExactlyAsync(bytes,token).ConfigureAwait(false);
            if(file.File.Length!=size||File.GetLastWriteTimeUtc(local).Ticks!=modified)throw new IOException("Local file changed during preview.");
            localText=DecodePreview(bytes).Text;localBytes=bytes.Length;localHash=Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(bytes));
        }
        var remoteEntry=await InspectPathAsync(remote,token).ConfigureAwait(false);
        if(expectedRemote&&remoteEntry==null)throw new IOException("Remote file disappeared since preview; preview differences again.");
        if(remoteEntry!=null){var read=await ReadRemoteAsync(remote,MaximumPreviewBytes,true,token).ConfigureAwait(false);remoteText=DecodePreview(read.Content!).Text;remoteBytes=read.Content!.Length;remoteHash=read.SHA256;}
        return new(localText,remoteText,localHash,remoteHash,localBytes,remoteBytes);
    }
}
