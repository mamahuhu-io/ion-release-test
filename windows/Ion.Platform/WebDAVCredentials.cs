using System.Runtime.InteropServices;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;

namespace Ion.Platform;

// One atomic protected selection record. The credential is DPAPI CurrentUser,
// bound to all configuration fields + profile ID; never written in plaintext.
[SupportedOSPlatform("windows")]
internal sealed class WebDAVCredentials : IDisposable
{
    internal sealed record Stored(int Version,WebDAVProfile Profile,byte[] ProtectedPassword);
    readonly SSHVaultFile file;
    internal Stored? Current {get;private set;}
    internal WebDAVCredentials(string data)
    {
        file=new(data,"webdav-target.json",Validate);
        try{byte[]? bytes=file.Read();Current=bytes==null?null:Decode(bytes);}catch{file.Dispose();throw;}
    }
    static Stored Decode(byte[] b)
    {
        var node=SSHSyncCodec.Parse(b);SSHSyncCodec.Keys(node,"Version","Profile","ProtectedPassword");SSHSyncCodec.Keys(node["Profile"]!.AsObject(),"Id","Endpoint","Username","Directory","Namespace");var s=JsonSerializer.Deserialize<Stored>(b) ?? throw new SyncFailure("invalid");
        if(s.Version!=1 || s.ProtectedPassword.Length is 0 or >16384)throw new SyncFailure("invalid");_ = s.Profile.Target();return s;
    }
    static void Validate(byte[] b){if(b.Length>32768)throw new SyncFailure("invalid");_ = Decode(b);}
    internal byte[]? Snapshot()=>file.ReadUnchanged();
    internal string Password()
    {
        _ = file.ReadUnchanged();var current=Current ?? throw new SyncFailure("authentication");byte[] plain=Protect(current.ProtectedPassword,current.Profile,false);
        try{return new UTF8Encoding(false,true).GetString(plain);}finally{CryptographicOperations.ZeroMemory(plain);}
    }
    internal void Save(WebDAVProfile profile,string password)
    {
        _ = profile.Target();byte[] input=Encoding.UTF8.GetBytes(password);try{var s=new Stored(1,profile,Protect(input,profile,true));file.Write(JsonSerializer.SerializeToUtf8Bytes(s));Current=s;}finally{CryptographicOperations.ZeroMemory(input);}
    }
    internal void Restore(byte[] bytes){file.Write(bytes);Current=Decode(bytes);}
    [StructLayout(LayoutKind.Sequential)]struct Blob{public int Length;public IntPtr Data;}
    [DllImport("crypt32.dll",CharSet=CharSet.Unicode,SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)]static extern bool CryptProtectData(ref Blob input,string? description,ref Blob entropy,IntPtr reserved,IntPtr prompt,uint flags,out Blob output);
    [DllImport("crypt32.dll",CharSet=CharSet.Unicode,SetLastError=true)] [return:MarshalAs(UnmanagedType.Bool)]static extern bool CryptUnprotectData(ref Blob input,IntPtr description,ref Blob entropy,IntPtr reserved,IntPtr prompt,uint flags,out Blob output);
    [DllImport("kernel32.dll")]static extern IntPtr LocalFree(IntPtr p);
    static byte[] Protect(byte[] bytes,WebDAVProfile profile,bool seal)
    {
        byte[] entropy=SHA256.HashData(JsonSerializer.SerializeToUtf8Bytes(profile));GCHandle a=GCHandle.Alloc(bytes,GCHandleType.Pinned),b=GCHandle.Alloc(entropy,GCHandleType.Pinned);Blob output=default;
        try
        {
            var input=new Blob{Length=bytes.Length,Data=a.AddrOfPinnedObject()};var extra=new Blob{Length=entropy.Length,Data=b.AddrOfPinnedObject()};
            bool ok=seal?CryptProtectData(ref input,null,ref extra,IntPtr.Zero,IntPtr.Zero,1,out output):CryptUnprotectData(ref input,IntPtr.Zero,ref extra,IntPtr.Zero,IntPtr.Zero,1,out output);
            if(!ok || output.Length is <1 or >16384)throw new SyncFailure("authentication");var result=new byte[output.Length];Marshal.Copy(output.Data,result,0,result.Length);return result;
        }
        finally{if(output.Data!=IntPtr.Zero){unsafe{CryptographicOperations.ZeroMemory(new Span<byte>((void*)output.Data,Math.Max(0,output.Length)));}LocalFree(output.Data);}a.Free();b.Free();CryptographicOperations.ZeroMemory(entropy);}
    }
    public void Dispose()=>file.Dispose();
}
