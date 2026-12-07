using System.Collections.Immutable;
using System.Runtime.Versioning;

namespace Ion.Platform;

// Immutable explicit regular-file mappings. Directory recursion remains a separate workflow.
[SupportedOSPlatform("windows")]
public sealed class SFTPFileSelection
{
    public bool Upload {get;}
    public string RemoteDirectory {get;}
    public ImmutableArray<SFTPBatchSelection> Pairs {get;}
    SFTPFileSelection(bool upload,string remoteDirectory,IEnumerable<SFTPBatchSelection> pairs)
    {
        Upload=upload;RemoteDirectory=remoteDirectory;Pairs=pairs.ToImmutableArray();
        if(Pairs.Length is <1 or >64)throw new InvalidDataException("Select 1–64 regular files.");
        var targets=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach(var pair in Pairs)
        {
            _=SSHSession.ValidateLocalTransferPath(pair.LocalPath);
            string target=upload?pair.RemotePath:pair.LocalPath;
            if(!targets.Add(target.Normalize(System.Text.NormalizationForm.FormC)))throw new InvalidDataException("Duplicate, case-insensitive or Unicode-normalized target names. Choose files with distinct target names.");
        }
    }
    public static SFTPFileSelection ForUpload(string remoteDirectory,IEnumerable<string> localFiles)
    {
        var paths=localFiles.ToArray();
        if(paths.Length is <1 or >64)throw new InvalidDataException("Select 1–64 regular files.");
        foreach(string path in paths)
        {
            _=SSHSession.ValidateLocalTransferPath(path);
            if((File.GetAttributes(path)&(FileAttributes.Directory|FileAttributes.ReparsePoint))!=0)throw new InvalidDataException("Select regular files; directories and links use a separate workflow.");
        }
        return new(true,remoteDirectory,paths.Select(path=>new SFTPBatchSelection(path,SFTPPath.Join(remoteDirectory,Path.GetFileName(path)))));
    }
    public static SFTPFileSelection ForDownload(string remoteDirectory,IEnumerable<SFTPEntry> entries,string localDirectory)
    {
        var files=entries.ToArray();
        if(files.Any(e=>e.Permissions==null||(e.Permissions.Value&0xf000)!=0x8000))throw new InvalidDataException("Select regular files only; directories and symbolic links are not downloaded by this action.");
        foreach(var file in files)if(file.Name!=Path.GetFileName(file.Name)||file.Name.IndexOfAny(Path.GetInvalidFileNameChars())>=0)throw new InvalidDataException("A selected name cannot be safely saved on Windows; choose Windows-compatible names through the advanced transfer workflow.");
        return new(false,remoteDirectory,files.Select(e=>new SFTPBatchSelection(Path.Combine(localDirectory,e.Name),SFTPPath.Join(remoteDirectory,e.Name))));
    }
    public SFTPFileSelection WithDownloadName(string name)
    {
        if(Upload||Pairs.Length!=1)throw new InvalidOperationException("A save name is available for a single download only.");
        if(string.IsNullOrEmpty(name)||name!=Path.GetFileName(name)||name.IndexOfAny(Path.GetInvalidFileNameChars())>=0)throw new InvalidDataException("Enter a single Windows-compatible file name.");
        return new(false,RemoteDirectory,[new(Path.Combine(Path.GetDirectoryName(Pairs[0].LocalPath)!,name),Pairs[0].RemotePath)]);
    }
    public void ValidatePlan(SFTPBatchPlan plan)
    {
        if(plan.Upload!=Upload||plan.Items.Length!=Pairs.Length||plan.Items.Any(i=>i.Directory))throw new InvalidDataException("The selected sources changed or include directories. Select regular files and preview again.");
        for(int i=0;i<Pairs.Length;i++)if(plan.Items[i].LocalPath!=Pairs[i].LocalPath||plan.Items[i].RemotePath!=Pairs[i].RemotePath)throw new InvalidDataException("The plan no longer matches the selected files.");
    }
}
