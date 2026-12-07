using System.Net.Sockets;
namespace Ion.Platform;

public sealed class SSHConnectionFailure(string code):IOException("SSH failure: "+code){public string Code{get;}=code;}
public sealed record SSHConnectionIssue(string Code,string Alias,string? Diagnostic=null)
{
    public string Title(string language) => Code == "cancelled"
        ? UILanguage.Legacy("SSH 连接已取消", "SSH connection cancelled", language)
        : UILanguage.Legacy("SSH 连接失败", "SSH connection failed", language);
    public string Message(string language)
    {
        string F(FormattableString zh, FormattableString en) => UILanguage.F(zh, en, language);
        string L(string zh,string en)=>UILanguage.Legacy(zh,en,language);string name=SessionTitleContext.Clean(Alias);
        return Code switch
        {
            "dns"=>F($"无法解析主机“{name}”。请检查主机地址，或在 SSH 管理中选择已保存的主机。",$"Could not resolve host “{name}”. Check the hostname or choose a saved host in SSH management."),
            "refused"=>F($"“{name}”拒绝连接，请检查 SSH 服务及端口。",$"“{name}” refused the connection. Check the SSH service and port."),
            "timeout"=>F($"连接“{name}”超时，请检查网络、地址和端口。",$"Connection to “{name}” timed out. Check the network, hostname and port."),
            "network"=>F($"无法连接“{name}”，请检查网络或 VPN。",$"Cannot reach “{name}”. Check the network or VPN."),
            "authentication"=>L("SSH 认证失败，请检查账号、密码或密钥。","SSH authentication failed. Check the account, password or key."),
            "key_binding"=>L("此主机的私钥需要在本机重新绑定，请在 SSH 管理中选择私钥文件。","Bind this host's private key on this device. Choose its key file in SSH management."),
            "host_key"=>L("主机密钥未获信任，连接已停止。","The host key was not trusted. Connection stopped."),
            "configuration"=>L("SSH 配置已变化或不受支持，请刷新主机并检查配置。","SSH configuration changed or is unsupported. Refresh the host and check its configuration."),
            "cancelled"=>L("本次连接已取消，未改连其他来源。","This connection was cancelled. No alternate source was used."),
            _=>F($"无法连接“{name}”。请检查连接配置后重试。",$"Could not connect to “{name}”. Check the connection settings and retry.")
        };
    }
}
public static class SSHConnectionErrors
{
    public static SSHConnectionIssue Describe(Exception error,string alias)
    {
        Exception current=error;for(int depth=0;depth<12;depth++)
        {
            if(current is SSHConnectionFailure typed)return new(typed.Code,alias,"SSHConnectionFailure / "+typed.Code);
            if(current is OperationCanceledException)return new("cancelled",alias);
            if(current is TimeoutException)return new("timeout",alias);
            if(current is SocketException socket)return new(socket.SocketErrorCode switch{SocketError.HostNotFound or SocketError.NoData or SocketError.TryAgain=>"dns",SocketError.ConnectionRefused=>"refused",SocketError.TimedOut=>"timeout",_=>"network"},alias,socket.SocketErrorCode+" ("+socket.NativeErrorCode+")");
            if(current.InnerException==null)break;current=current.InnerException;
        }
        return new("connection",alias,current.GetType().Name);
    }
}
