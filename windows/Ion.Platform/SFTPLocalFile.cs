using Microsoft.Win32.SafeHandles;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Runtime.Versioning;

namespace Ion.Platform;

// Windows no-delete parent handles hold the selected path stable through commit.
[SupportedOSPlatform("windows")]
internal sealed class SFTPLocalFile : IDisposable
{
    readonly List<SafeFileHandle> parents=[];
    public readonly string PathName;
    public FileStream? File {get;private set;}
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern SafeFileHandle CreateFileW(string path,uint access,uint share,IntPtr security,uint disposition,uint flags,IntPtr template);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool SetFileInformationByHandle(SafeFileHandle file,int kind,byte[] information,uint length);
    [DllImport("kernel32.dll",SetLastError=true)] static extern bool GetFileInformationByHandleEx(SafeFileHandle file,int kind,out Tag information,uint length);
    [StructLayout(LayoutKind.Sequential)] struct Tag {public uint Attributes,ReparseTag;}
    static SafeFileHandle Open(string path,uint access,uint share,uint disposition,uint flags)
    {
        var handle=CreateFileW(@"\\?\"+path,access,share,IntPtr.Zero,disposition,flags,IntPtr.Zero);
        if(handle.IsInvalid) {handle.Dispose();throw new IOException("Cannot safely open local transfer path.",new Win32Exception(Marshal.GetLastWin32Error()));}
        return handle;
    }
    static void Regular(SafeFileHandle handle,bool directory)
    {
        if(!GetFileInformationByHandleEx(handle,9,out var tag,8)) throw new IOException("Cannot inspect local path handle.");
        if((tag.Attributes&0x400)!=0 || ((tag.Attributes&0x10)!=0)!=directory) throw new IOException("Local links/reparse points and non-regular transfer objects are not supported.");
    }
    public static string Validate(string path)
    {
        if(!System.IO.Path.IsPathFullyQualified(path) || path.StartsWith(@"\\") || path.Length<3 || path[1]!=':' || path[2]!='\\') throw new InvalidDataException("Use an absolute local drive path; UNC/device paths are not supported in W4b.");
        string full=System.IO.Path.GetFullPath(path);
        foreach(string part in path[3..].Split('\\'))
        {
            string stem=part.Split('.')[0].ToUpperInvariant();
            if(part.Length==0 || part is "." or ".." || part.EndsWith(' ') || part.EndsWith('.') || part.IndexOfAny(System.IO.Path.GetInvalidFileNameChars())>=0 ||
                stem is "CON" or "PRN" or "AUX" or "NUL" || stem.Length==4 && (stem.StartsWith("COM") || stem.StartsWith("LPT")) && (char.IsDigit(stem[3]) || "¹²³".Contains(stem[3])))
                throw new InvalidDataException("Invalid, reserved or ambiguous Windows path component.");
        }
        return full;
    }
    public SFTPLocalFile(string path)
    {
        PathName=Validate(path);
        try
        {
            string directory=System.IO.Path.GetDirectoryName(PathName)!;
            var chain=new Stack<string>();
            for(string? p=directory;p!=null;p=System.IO.Path.GetDirectoryName(p)) chain.Push(p);
            while(chain.TryPop(out var p)) {var handle=Open(p,0x80,3,3,0x02200000);parents.Add(handle);Regular(handle,true);}
        }
        catch {Dispose();throw;}
    }
    public void OpenSource(bool exclusive=false)
    {
        var handle=Open(PathName,0x80000000,exclusive?0u:1u,3,0x00200000);
        try {Regular(handle,false);File=new FileStream(handle,FileAccess.Read,65536,false);}
        catch {handle.Dispose();throw;}
    }
    public void CreateTemporary(string temp)
    {
        if(System.IO.Path.GetDirectoryName(temp)!=System.IO.Path.GetDirectoryName(PathName)) throw new IOException("Temporary file must be in target directory.");
        var handle=Open(temp,0xc0010000,0,1,0x80200000);
        try {Regular(handle,false);File=new FileStream(handle,FileAccess.ReadWrite,65536,false);}
        catch {handle.Dispose();throw;}
    }
    public void OpenTemporary(string temp)
    {
        if(System.IO.Path.GetDirectoryName(temp)!=System.IO.Path.GetDirectoryName(PathName))throw new IOException("Recovery temporary path escaped target directory.");
        var handle=Open(temp,0xc0010000,0,3,0x80200000);
        try{Regular(handle,false);File=new FileStream(handle,FileAccess.ReadWrite,65536,false);}catch{handle.Dispose();throw;}
    }
    public static SFTPLocalFile GuardDirectory(string path)=>new(System.IO.Path.Combine(path,".ion-directory-guard"));
    public void CloseFile() {File?.Dispose();File=null;}
    public void Commit(string temp,bool replace=false)
    {
        if(File==null || System.IO.Path.GetDirectoryName(temp)!=System.IO.Path.GetDirectoryName(PathName)) throw new IOException("No owned temporary handle.");
        if(IntPtr.Size!=8) throw new PlatformNotSupportedException("Only Windows ARM64/x64 are supported.");
        File.Flush(true);
        byte[] name=System.Text.Encoding.Unicode.GetBytes(@"\\?\"+PathName);
        byte[] info=new byte[20+name.Length]; // Win64 FILE_RENAME_INFO, ReplaceIfExists=false.
        BitConverter.GetBytes((uint)name.Length).CopyTo(info,16);name.CopyTo(info,20);info[0]=replace?(byte)1:(byte)0;
        if(!SetFileInformationByHandle(File.SafeFileHandle,3,info,(uint)info.Length))
            throw new IOException("Local target commit failed without overwrite ("+Marshal.GetLastWin32Error()+").",new Win32Exception(Marshal.GetLastWin32Error()));
    }
    internal static void DeleteChecked(string path,bool directory,long size,long modified,string? sha256=null,uint? attributes=null)
    {
        using var parents=new SFTPLocalFile(path);
        using var handle=Open(path,sha256==null?0x00010080u:0x80010080u,3,3,0x02200000);
        Regular(handle,directory);
        if(attributes!=null&&(uint)System.IO.File.GetAttributes(path)!=attributes)throw new IOException("Mirror target attributes changed; preview again.");
        if(directory)
        {
            if(Directory.EnumerateFileSystemEntries(path).Any())throw new IOException("Mirror directory is no longer empty; preview again.");
        }
        else
        {
            if(RandomAccess.GetLength(handle)!=size||System.IO.File.GetLastWriteTimeUtc(path).Ticks!=modified)throw new IOException("Mirror target changed; preview again.");
        }
        if(sha256!=null)
        {
            using var file=new FileStream(handle,FileAccess.Read);
            if(Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(file))!=sha256)throw new IOException("Mirror target content changed; preview again.");
            if(!SetFileInformationByHandle(handle,4,new byte[]{1},1))throw new IOException("Cannot delete checked mirror target.",new Win32Exception(Marshal.GetLastWin32Error()));
            return;
        }
        if(!SetFileInformationByHandle(handle,4,new byte[]{1},1))throw new IOException("Cannot delete checked mirror target.",new Win32Exception(Marshal.GetLastWin32Error()));
    }
    public void Dispose() {CloseFile();foreach(var handle in parents) handle.Dispose();parents.Clear();}
}
