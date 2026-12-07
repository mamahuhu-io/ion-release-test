using System.Collections.Immutable;
using System.Runtime.Versioning;
namespace Ion.Platform;

[SupportedOSPlatform("windows")]
public static class SFTPWorkflowSelection
{
    public static ImmutableArray<SFTPBatchSelection> Upload(string remote,IEnumerable<string> paths)
    {
        var entries=paths.ToArray();if(entries.Length is <1 or >64)throw new InvalidDataException("Select 1–64 files or folders.");
        return Validate(entries.Select(path=>
        {
            _=SSHSession.ValidateLocalTransferPath(path);
            if((File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0)throw new InvalidDataException("Links/reparse points are not followed.");
            string name=Path.GetFileName(Path.TrimEndingDirectorySeparator(path));if(name.Length==0||name.Contains(':'))throw new InvalidDataException("Select a folder below the drive root, or use directory synchronization.");
            return new SFTPBatchSelection(path,SFTPPath.Join(remote,name));
        }),true);
    }
    public static ImmutableArray<SFTPBatchSelection> Download(string remote,IEnumerable<SFTPEntry> entries,string local)
    {
        var files=entries.ToArray();if(files.Length is <1 or >64)throw new InvalidDataException("Select 1–64 files or folders.");
        return Validate(files.Select(file=>
        {
            if(file.Permissions==null||(file.Permissions.Value&0xf000) is not (0x8000 or 0x4000))throw new InvalidDataException("Only regular files and directories are supported; links are not followed.");
            if(file.Name!=Path.GetFileName(file.Name)||file.Name.IndexOfAny(Path.GetInvalidFileNameChars())>=0)throw new InvalidDataException("A selected name cannot safely be saved on Windows.");
            return new SFTPBatchSelection(Path.Combine(local,file.Name),SFTPPath.Join(remote,file.Name));
        }),false);
    }
    static ImmutableArray<SFTPBatchSelection> Validate(IEnumerable<SFTPBatchSelection> values,bool upload)
    {
        var pairs=values.ToImmutableArray();var targets=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach(var pair in pairs){_=SSHSession.ValidateLocalTransferPath(pair.LocalPath);if(!targets.Add((upload?pair.RemotePath:pair.LocalPath).Normalize(System.Text.NormalizationForm.FormC)))throw new InvalidDataException("Target names collide in case or Unicode normalization.");}
        return pairs;
    }
}
