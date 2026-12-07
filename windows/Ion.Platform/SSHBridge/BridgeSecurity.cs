using System.ComponentModel;
using System.IO.Pipes;
using System.Runtime.InteropServices;
using System.Security.Principal;
using Microsoft.Win32.SafeHandles;

namespace Ion.Platform.SSHBridge;

[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal static class BridgeSecurity
{
    internal static string LogonSid(WindowsIdentity identity)
    {
        // WindowsIdentity.Groups filters logon groups. Read TokenLogonSid instead.
        GetTokenInformation(identity.AccessToken,28,0,0,out uint size);
        if(size<IntPtr.Size*2+4 || size>65536)throw new IOException("Logon SID unavailable.");
        nint buffer=Marshal.AllocHGlobal((int)size);
        try
        {
            if(!GetTokenInformation(identity.AccessToken,28,buffer,size,out _) || Marshal.ReadInt32(buffer)!=1)throw new IOException("Logon SID unavailable.");
            string sid=new SecurityIdentifier(Marshal.ReadIntPtr(buffer,IntPtr.Size)).Value;
            if(!sid.StartsWith("S-1-5-5-",StringComparison.Ordinal))throw new IOException("Invalid logon SID.");
            return sid;
        }
        finally{Marshal.FreeHGlobal(buffer);}
    }
    internal static NamedPipeServerStream Server(string name)
    {
        using var identity=WindowsIdentity.GetCurrent();
        if(!ConvertStringSecurityDescriptorToSecurityDescriptorW($"D:P(A;;GA;;;{LogonSid(identity)})",1,out nint descriptor,out _))throw new Win32Exception();
        try
        {
            var security=new SecurityAttributes{Length=Marshal.SizeOf<SecurityAttributes>(),Descriptor=descriptor};
            // First instance prevents pipe-name squatting; 0x8 rejects remote clients.
            var handle=CreateNamedPipeW(@"\\.\pipe\"+name,0x40080003,8,1,65536,65536,0,ref security);
            if(handle.IsInvalid){handle.Dispose();throw new Win32Exception();}
            try{return new NamedPipeServerStream(PipeDirection.InOut,true,false,handle);}catch{handle.Dispose();throw;}
        }
        finally{LocalFree(descriptor);}
    }
    internal static BridgePeer Peer(NamedPipeServerStream pipe,string helper,Func<nint,bool> inPane)
    {
        if(!GetNamedPipeClientProcessId(pipe.SafePipeHandle,out uint pid))throw new Win32Exception();
        var process=OpenProcess(0x101000,false,pid);
        if(process.IsInvalid){process.Dispose();throw new IOException("SSH bridge peer unavailable.");}
        try
        {
            if(!ProcessIdToSessionId(pid,out uint remoteSession)||!ProcessIdToSessionId((uint)Environment.ProcessId,out uint session)||session!=remoteSession)throw new IOException("SSH bridge peer session mismatch.");
            if(!OpenProcessToken(process,8,out var token))throw new Win32Exception();
            using(token)using(var identity=new WindowsIdentity(token.DangerousGetHandle()))using(var current=WindowsIdentity.GetCurrent())
                if(LogonSid(identity)!=LogonSid(current))throw new IOException("SSH bridge logon mismatch.");
            var path=new System.Text.StringBuilder(32768);uint size=(uint)path.Capacity;
            if(!QueryFullProcessImageNameW(process,0,path,ref size)||!Path.GetFullPath(path.ToString()).Equals(helper,StringComparison.OrdinalIgnoreCase)||!inPane(process.DangerousGetHandle()))throw new IOException("SSH bridge peer identity mismatch.");
            if(WaitForSingleObject(process,0)!=258)throw new IOException("SSH bridge peer exited.");
            return new(process,pid);
        }
        catch{process.Dispose();throw;}
    }
    internal static void SamePeer(NamedPipeServerStream pipe,BridgePeer peer)
    {
        if(peer.Exited || !GetNamedPipeClientProcessId(pipe.SafePipeHandle,out uint pid)||pid!=peer.Id)throw new IOException("SSH bridge channel identity mismatch.");
    }
    internal static void VerifyServer(NamedPipeClientStream pipe,int expected)
    {
        if(!GetNamedPipeServerProcessId(pipe.SafePipeHandle,out uint pid)||pid!=expected)throw new IOException("SSH bridge server identity mismatch.");
    }
    [StructLayout(LayoutKind.Sequential)] struct SecurityAttributes{public int Length;public nint Descriptor;public int Inherit;}
    [DllImport("advapi32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern bool ConvertStringSecurityDescriptorToSecurityDescriptorW(string text,uint revision,out nint descriptor,out uint size);
    [DllImport("kernel32.dll")] static extern nint LocalFree(nint value);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode,SetLastError=true)] static extern SafePipeHandle CreateNamedPipeW(string name,uint openMode,uint pipeMode,uint instances,uint output,uint input,uint timeout,ref SecurityAttributes security);
    [DllImport("kernel32.dll",SetLastError=true)] static extern SafeProcessHandle OpenProcess(uint access,bool inherit,uint pid);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool OpenProcessToken(SafeProcessHandle process,uint access,out SafeAccessTokenHandle token);
    [DllImport("advapi32.dll",SetLastError=true)] static extern bool GetTokenInformation(SafeAccessTokenHandle token,int kind,nint data,uint size,out uint needed);
    [DllImport("kernel32.dll")] static extern bool ProcessIdToSessionId(uint pid,out uint session);
    [DllImport("kernel32.dll",CharSet=CharSet.Unicode)] static extern bool QueryFullProcessImageNameW(SafeProcessHandle process,uint flags,System.Text.StringBuilder path,ref uint size);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeClientProcessId(SafePipeHandle pipe,out uint pid);
    [DllImport("kernel32.dll")] static extern bool GetNamedPipeServerProcessId(SafePipeHandle pipe,out uint pid);
    [DllImport("kernel32.dll")] internal static extern uint WaitForSingleObject(SafeProcessHandle handle,uint timeout);
}
[System.Runtime.Versioning.SupportedOSPlatform("windows")]
internal sealed class BridgePeer(SafeProcessHandle process,uint id) : IDisposable
{
    public uint Id {get;}=id;
    public bool Exited=>BridgeSecurity.WaitForSingleObject(process,0)!=258;
    public void Dispose()=>process.Dispose();
}
