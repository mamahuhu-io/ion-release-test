namespace Ion.Platform;

public sealed record SFTPDestinationSnapshot(long Size,long Modified,uint Permissions);
public sealed record SFTPConflict(Guid Id,Guid BatchId,bool Upload,string LocalPath,string RemotePath,SFTPDestinationSnapshot Destination);
public sealed record SFTPConflictAnswer(SFTPConflictChoice Choice,bool ApplyToBatch=false);

public sealed partial class SSHSession
{
    internal async Task<SFTPDestinationSnapshot?> DestinationAsync(bool upload,string local,string remote,CancellationToken token)
    {
        if(upload)
        {
            await CheckRemoteParents(remote,token).ConfigureAwait(false);var entry=await InspectPathAsync(remote,token).ConfigureAwait(false);
            if(entry==null)return null;
            if(entry.Permissions is not {} permissions||(permissions&0xf000)!=0x8000||entry.Size==null||entry.ModifiedUnixSeconds==null)throw new IOException("Destination must be a regular file; links and directories cannot be replaced.");
            return new(checked((long)entry.Size.Value),checked((long)entry.ModifiedUnixSeconds.Value),permissions);
        }
        return LocalDestination(local);
    }
    internal static SFTPDestinationSnapshot? LocalDestination(string path)
    {
        using var guard=new SFTPLocalFile(path);if(!File.Exists(path)&&!Directory.Exists(path))return null;
        guard.OpenSource();return new(guard.File!.Length,File.GetLastWriteTimeUtc(path).Ticks,0);
    }
}
