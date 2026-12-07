using System.Buffers.Binary;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace Ion.Platform.SSHBridge;

public sealed record SSHBridgeEndpoint(string Pipe,Guid PaneId,string Capability,int HostProcessId)
{
    public IReadOnlyDictionary<string,string> EnvironmentVariables()=>new Dictionary<string,string>
    {
        ["ION_SSH_BRIDGE_PIPE"]=Pipe,["ION_SSH_BRIDGE_PANE"]=PaneId.ToString("N"),
        ["ION_SSH_BRIDGE_CAPABILITY"]=Capability,["ION_SSH_BRIDGE_HOST"]=HostProcessId.ToString()
    };
    // Capabilities must not appear in automatic diagnostic formatting.
    public override string ToString()=>$"SSHBridgeEndpoint {{ PaneId = {PaneId} }}";
    public static SSHBridgeEndpoint FromEnvironment()
    {
        string Read(string name)=>Environment.GetEnvironmentVariable(name)??throw new InvalidDataException("SSH bridge context unavailable.");
        var result=new SSHBridgeEndpoint(Read("ION_SSH_BRIDGE_PIPE"),Guid.ParseExact(Read("ION_SSH_BRIDGE_PANE"),"N"),Read("ION_SSH_BRIDGE_CAPABILITY"),int.Parse(Read("ION_SSH_BRIDGE_HOST")));
        if(!result.Pipe.StartsWith("ion-ssh-v1-",StringComparison.Ordinal) || result.Pipe.Length!=43 || result.Capability.Length!=64 || !result.Capability.All(Uri.IsHexDigit) || result.HostProcessId<=0)
            throw new InvalidDataException("Invalid SSH bridge context.");
        return result;
    }
}
internal sealed record BridgeMessage(string Kind)
{
    public int Version {get;init;}=1;
    public Guid PaneId {get;init;}
    public Guid InvocationId {get;init;}
    public string? Capability {get;init;}
    public SSHBridgeTarget? Target {get;init;}
    public string? InputPipe {get;init;}
    public string? OutputPipe {get;init;}
    public int Cols {get;init;}
    public int Rows {get;init;}
    public int ExitCode {get;init;}
    public bool Restored {get;init;}
    [JsonIgnore(Condition=JsonIgnoreCondition.WhenWritingNull)]public string? Source {get;init;}
    [JsonIgnore(Condition=JsonIgnoreCondition.WhenWritingNull)]public string? Language {get;init;}
    public override string ToString()=>$"BridgeMessage {{ Kind = {Kind}, InvocationId = {InvocationId} }}";
}
internal sealed class BridgeWire(Stream stream)
{
    const int Limit=8192;
    static readonly JsonSerializerOptions json=new(){MaxDepth=8,UnmappedMemberHandling=JsonUnmappedMemberHandling.Disallow};
    readonly SemaphoreSlim writer=new(1,1);
    public async Task Send(BridgeMessage message,CancellationToken token)
    {
        byte[] bytes=JsonSerializer.SerializeToUtf8Bytes(message,json);
        if(bytes.Length>Limit)throw new InvalidDataException("SSH bridge frame too large.");
        await writer.WaitAsync(token).ConfigureAwait(false);
        try{byte[] header=new byte[4];BinaryPrimitives.WriteInt32LittleEndian(header,bytes.Length);await stream.WriteAsync(header,token).ConfigureAwait(false);await stream.WriteAsync(bytes,token).ConfigureAwait(false);}
        finally{writer.Release();}
    }
    public async Task<BridgeMessage> Read(CancellationToken token)
    {
        byte[] header=new byte[4];await stream.ReadExactlyAsync(header,token).ConfigureAwait(false);
        int length=BinaryPrimitives.ReadInt32LittleEndian(header);
        if(length is <2 or >Limit)throw new InvalidDataException("Invalid SSH bridge frame length.");
        byte[] bytes=new byte[length];await stream.ReadExactlyAsync(bytes,token).ConfigureAwait(false);
        var result=JsonSerializer.Deserialize<BridgeMessage>(bytes,json)??throw new InvalidDataException("Empty SSH bridge message.");
        if(result.Version!=1 || string.IsNullOrEmpty(result.Kind) || result.Kind.Length>32)throw new InvalidDataException("Unsupported SSH bridge protocol.");
        return result;
    }
    internal static string Capability()=>Convert.ToHexString(RandomNumberGenerator.GetBytes(32));
    internal static bool Match(string? supplied,string expected)=>supplied?.Length==64 && CryptographicOperations.FixedTimeEquals(Encoding.ASCII.GetBytes(supplied),Encoding.ASCII.GetBytes(expected));
    internal static void Size(int cols,int rows){if(cols is <1 or >1000 || rows is <1 or >1000)throw new InvalidDataException("Invalid terminal dimensions.");}
}
