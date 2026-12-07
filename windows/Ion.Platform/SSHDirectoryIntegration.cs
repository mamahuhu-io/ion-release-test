using System.Diagnostics;
using System.Text;
namespace Ion.Platform;

public static class SSHDirectoryIntegration
{
    // Executed on a noninteractive, authenticated channel, never pasted into a
    // running terminal. Unsupported shells/exec-disabled servers retain Shell.
    public const string Probe="sh -c 'command -v mktemp >/dev/null 2>&1 && command -v base64 >/dev/null 2>&1 || exit 1; test -x \"${SHELL-}\" || exit 1; case \"${SHELL-}\" in /*/bash) \"$SHELL\" -c '\"'\"'test \"${BASH_VERSINFO[0]}\" -gt 4 || { test \"${BASH_VERSINFO[0]}\" -eq 4 && test \"${BASH_VERSINFO[1]}\" -ge 4; }'\"'\"' || exit 1;; /*/zsh) :;; *) exit 1;; esac; printf ION_CWD_SUPPORTED_V1'";
    public static string Command(string hook,string failureReport)
    {
        using var stream=typeof(SSHDirectoryIntegration).Assembly.GetManifestResourceStream("Ion.Platform.Resources.remote-directory-bootstrap.sh")!;
        using var reader=new StreamReader(stream);
        string script=reader.ReadToEnd().Replace("@ION_HOOK@",hook,StringComparison.Ordinal).Replace("@ION_FAILURE@",failureReport,StringComparison.Ordinal);
        return "sh -c '"+script.Replace("'","'\"'\"'",StringComparison.Ordinal)+"'";
    }
}
public sealed partial class SSHSession
{
    unsafe bool SupportsDirectoryIntegration(Peer peer)
    {
        Status="Checking remote shell";
        IntPtr channel=Pointer(peer,()=>SSHNative.Channel(peer.Session),"directory capability channel");
        try
        {
            int rc=0;Retry(()=>{rc=SSHNative.Exec(channel,SSHDirectoryIntegration.Probe);return rc==-22?0:rc;},"directory capability probe");
            if(rc==-22)return false;
            var result=new StringBuilder();int total=0;byte[] buffer=new byte[4096];var clock=Stopwatch.StartNew();
            fixed(byte* bytes=buffer)
            {
                while(clock.Elapsed<TimeSpan.FromSeconds(5))
                {
                    cancel.Token.ThrowIfCancellationRequested();bool received=false;
                    for(int stream=0;stream<2;stream++)
                    {
                        nint n=SSHNative.Read(channel,stream,(IntPtr)bytes,(nuint)buffer.Length);
                        if(n>0){received=true;total+=(int)n;if(total>32768)return false;if(stream==0)result.Append(Encoding.UTF8.GetString(buffer,0,(int)n));}
                        else if(n<0&&n!=SSHNative.Again)throw new IOException($"SSH capability read failed ({n}).");
                    }
                    if(SSHNative.Eof(channel)!=0&&!received)return SSHNative.Exit(channel)==0&&result.ToString().TrimEnd().EndsWith("ION_CWD_SUPPORTED_V1",StringComparison.Ordinal);
                    if(!received)Wait();
                }
            }
            return false;
        }
        finally{Retry(()=>SSHNative.ChannelFree(channel),"directory capability cleanup");}
    }
}
