using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
namespace Ion.Platform;

[System.Runtime.Versioning.SupportedOSPlatform("windows")]
public static class SSHBackupFile
{
    [StructLayout(LayoutKind.Sequential)]struct Information{public uint Attributes,CreationLow,CreationHigh,AccessLow,AccessHigh,WriteLow,WriteHigh,Volume,SizeHigh,SizeLow,Links,IndexHigh,IndexLow;}
    [DllImport("kernel32.dll",SetLastError=true)]static extern bool GetFileInformationByHandle(SafeFileHandle file,out Information info);
    static void SingleLink(SafeFileHandle handle){if(!GetFileInformationByHandle(handle,out var info)||info.Links!=1)throw new IOException("Backup files cannot have multiple links.");}
    public static async Task<byte[]> ReadAsync(string path,CancellationToken token=default)
    {
        using var file=new SFTPLocalFile(path);file.OpenSource();SingleLink(file.File!.SafeFileHandle);long length=file.File.Length;if(length>SSHVaultCrypto.MaximumEnvelopeBytes||length==0)throw new InvalidDataException("Backup size is invalid.");var bytes=new byte[checked((int)length)];await file.File.ReadExactlyAsync(bytes,token).ConfigureAwait(false);if(file.File.Length!=length)throw new IOException("Backup changed during read.");return bytes;
    }
    public static async Task WriteAsync(string path,byte[] bytes,bool replace=false,CancellationToken token=default)
    {
        _=SSHVaultCrypto.Decode(bytes);using var file=new SFTPLocalFile(path);string temporary=Path.Combine(Path.GetDirectoryName(path)!,".ion-backup-"+Guid.NewGuid().ToString("N")+".tmp");bool committed=false;
        try
        {
            file.CreateTemporary(temporary);await file.File!.WriteAsync(bytes,token).ConfigureAwait(false);file.File.Flush(true);token.ThrowIfCancellationRequested();
            // A picker may create an empty selected file. Inspect any existing
            // target without following links before the atomic replacement.
            if(replace){bool exists;try{_=File.GetAttributes(path);exists=true;}catch(FileNotFoundException){exists=false;}catch(DirectoryNotFoundException){exists=false;}if(exists){using var target=new SFTPLocalFile(path);target.OpenSource();SingleLink(target.File!.SafeFileHandle);}}
            file.Commit(temporary,replace);committed=true;
        }
        finally{file.CloseFile();if(!committed&&File.Exists(temporary))File.Delete(temporary);}
    }
}
