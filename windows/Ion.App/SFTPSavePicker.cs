using System.Runtime.InteropServices;
namespace Ion.App;

// Select a name without creating/truncating a destination. StorageFile save pickers
// may create a placeholder; collision decisions belong to our transfer queue.
static class SFTPSavePicker
{
    [StructLayout(LayoutKind.Sequential,CharSet=CharSet.Unicode)]
    struct OpenFileName
    {
        public int Size;public nint Owner,Instance;public string? Filter,CustomFilter;public int MaxCustomFilter,FilterIndex;
        public nint File;public int MaxFile;public nint FileTitle;public int MaxFileTitle;public string? InitialDirectory,Title;public uint Flags;
        public ushort FileOffset,ExtensionOffset;public string? DefaultExtension;public nint CustomData,Hook;public string? Template;public nint Reserved;public int Reserved2;public uint FlagsEx;
    }
    [DllImport("comdlg32.dll",CharSet=CharSet.Unicode,ExactSpelling=true)]
    [return:MarshalAs(UnmanagedType.Bool)]static extern bool GetSaveFileNameW(ref OpenFileName value);
    [DllImport("comdlg32.dll")]static extern uint CommDlgExtendedError();
    internal static string? Choose(nint owner,string name)
    {
        const int capacity=32768;
        if(name.Length>=capacity||name.Contains('\0'))throw new ArgumentException("Invalid save filename.",nameof(name));
        // OPENFILENAME.lpstrFile is a writable caller-owned UTF-16 buffer.
        // StringBuilder fields cannot be marshaled inside a structure.
        nint buffer=Marshal.AllocHGlobal(capacity*sizeof(char));
        try
        {
            char[] initial=new char[capacity];name.CopyTo(0,initial,0,name.Length);Marshal.Copy(initial,0,buffer,capacity);
            var value=new OpenFileName{Size=Marshal.SizeOf<OpenFileName>(),Owner=owner,File=buffer,MaxFile=capacity,Filter="All files\0*.*\0\0",Title=Ion.Platform.UILanguage.L("下载另存为","Save download as"),Flags=0x80000|0x800|0x8|0x4};
            if(GetSaveFileNameW(ref value))return Marshal.PtrToStringUni(buffer);
            var error=CommDlgExtendedError();if(error!=0)throw new IOException("Save picker failed ("+error+").");return null;
        }
        finally{Marshal.FreeHGlobal(buffer);}
    }
}
