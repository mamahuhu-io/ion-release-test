using System.Runtime.InteropServices;
namespace Ion.Platform;
internal static partial class SSHNative
{
    [DllImport(Dll, EntryPoint="ion_sftp_active", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPActive();
    [DllImport(Dll, EntryPoint="ion_sftp_handles", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPHandles();
    [DllImport(Dll, EntryPoint="ion_sftp_attrs_size", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPAttributesSize();
    [StructLayout(LayoutKind.Sequential)] internal struct SFTPAttributes { internal ulong Size, Modified; internal uint Permissions, Flags; }
    [DllImport(Dll, EntryPoint="ion_sftp_init", CallingConvention=CallingConvention.Cdecl)] internal static extern IntPtr SFTPInit(IntPtr session);
    [DllImport(Dll, EntryPoint="ion_sftp_shutdown", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPShutdown(IntPtr sftp);
    [DllImport(Dll, EntryPoint="ion_sftp_error", CallingConvention=CallingConvention.Cdecl)] internal static extern uint SFTPError(IntPtr sftp);
    [DllImport(Dll, EntryPoint="ion_sftp_realpath", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPRealpath(IntPtr sftp,IntPtr path,uint size,IntPtr output,uint capacity);
    [DllImport(Dll, EntryPoint="ion_sftp_opendir", CallingConvention=CallingConvention.Cdecl)] internal static extern IntPtr SFTPOpenDirectory(IntPtr sftp,IntPtr path,uint size);
    [DllImport(Dll, EntryPoint="ion_sftp_readdir", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPReadDirectory(IntPtr handle,IntPtr output,nuint capacity,out SFTPAttributes attributes);
    [DllImport(Dll, EntryPoint="ion_sftp_close", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPClose(IntPtr handle);
    [DllImport(Dll, EntryPoint="ion_sftp_file", CallingConvention=CallingConvention.Cdecl)] internal static extern IntPtr SFTPFile(IntPtr s,IntPtr path,uint size,int create);
    [DllImport(Dll, EntryPoint="ion_sftp_lstat", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPLstat(IntPtr s,IntPtr path,uint size,out SFTPAttributes a);
    [DllImport(Dll, EntryPoint="ion_sftp_fstat", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPFstat(IntPtr h,out SFTPAttributes a);
    [DllImport(Dll, EntryPoint="ion_sftp_read", CallingConvention=CallingConvention.Cdecl)] internal static extern nint SFTPRead(IntPtr h,IntPtr p,nuint n);
    [DllImport(Dll, EntryPoint="ion_sftp_write", CallingConvention=CallingConvention.Cdecl)] internal static extern nint SFTPWrite(IntPtr h,IntPtr p,nuint n);
    [DllImport(Dll, EntryPoint="ion_sftp_seek", CallingConvention=CallingConvention.Cdecl)] internal static extern void SFTPSeek(IntPtr h,ulong offset);
    [DllImport(Dll, EntryPoint="ion_sftp_rewind", CallingConvention=CallingConvention.Cdecl)] internal static extern void SFTPRewind(IntPtr h);
    [DllImport(Dll, EntryPoint="ion_sftp_mkdir", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPMkdir(IntPtr s,IntPtr path,uint size);
    [DllImport(Dll, EntryPoint="ion_sftp_commit", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPCommit(IntPtr s,IntPtr source,uint sourceSize,IntPtr target,uint targetSize);
    [DllImport(Dll, EntryPoint="ion_sftp_replace", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPReplace(IntPtr s,IntPtr source,uint sourceSize,IntPtr target,uint targetSize);
    [DllImport(Dll, EntryPoint="ion_sftp_unlink", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPUnlink(IntPtr s,IntPtr path,uint size);
    [DllImport(Dll, EntryPoint="ion_sftp_rmdir", CallingConvention=CallingConvention.Cdecl)] internal static extern int SFTPRemoveDirectory(IntPtr s,IntPtr path,uint size);
}
