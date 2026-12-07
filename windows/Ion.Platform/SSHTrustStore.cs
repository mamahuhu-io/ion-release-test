using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text.Json;

namespace Ion.Platform;

public sealed record SSHTrustChallenge(SSHHostKey Key, string? PreviousFingerprint);
[SupportedOSPlatform("windows")]
public sealed class SSHTrustStore : IDisposable
{
    sealed record Entry(string Host, int Port, string Blob);
    sealed record Registry(int Version, Entry[] Entries);
    readonly SSHVaultFile file;
    readonly SemaphoreSlim gate = new(1);
    Registry registry;
    static Registry Decode(byte[] bytes)
    {
        if (bytes.Length > 4 * 1024 * 1024) throw new InvalidDataException("Host trust registry exceeds 4 MiB.");
        var reader=new Utf8JsonReader(bytes,new JsonReaderOptions {MaxDepth=8}); var names=new Stack<HashSet<string>>();
        while(reader.Read()) { if(reader.TokenType==JsonTokenType.StartObject) names.Push(new(StringComparer.Ordinal)); else if(reader.TokenType==JsonTokenType.EndObject) names.Pop(); else if(reader.TokenType==JsonTokenType.PropertyName && !names.Peek().Add(reader.GetString()!)) throw new InvalidDataException("Duplicate trust property."); }
        var value = JsonSerializer.Deserialize<Registry>(bytes,new JsonSerializerOptions {MaxDepth=8,UnmappedMemberHandling=System.Text.Json.Serialization.JsonUnmappedMemberHandling.Disallow}) ?? throw new InvalidDataException("Invalid host trust registry.");
        if (value.Version != 1 || value.Entries == null || value.Entries.Length > 10000) throw new InvalidDataException("Unsupported host trust registry.");
        var endpoints = new HashSet<string>(StringComparer.Ordinal);
        foreach (var e in value.Entries) { if (string.IsNullOrWhiteSpace(e.Host) || e.Host.Length > 4096 || e.Port is < 1 or > 65535 || !endpoints.Add(e.Host + ":" + e.Port) || Convert.FromBase64String(e.Blob).Length is < 4 or > 16384) throw new InvalidDataException("Invalid host trust entry."); }
        return value;
    }
    public SSHTrustStore(AppPaths paths)
    {
        file = new(paths.Data,"known-hosts.json", bytes => Decode(bytes));
        try { var bytes = file.Read(); registry = bytes == null ? new(1,[]) : Decode(bytes); } catch { file.Dispose(); throw; }
    }
    public async Task<bool> VerifyAsync(SSHHostKey key, Func<SSHTrustChallenge, CancellationToken, Task<bool>> confirm, CancellationToken token)
    {
        await gate.WaitAsync(token).ConfigureAwait(false);
        try
        {
            _ = file.ReadUnchanged();
            string host = key.Hostname.ToLowerInvariant(); var known = registry.Entries.SingleOrDefault(e => e.Host == host && e.Port == key.Port);
            if (known != null && CryptographicOperations.FixedTimeEquals(Convert.FromBase64String(known.Blob),key.Blob)) return true;
            string? previous = known == null ? null : "SHA256:" + Convert.ToBase64String(SHA256.HashData(Convert.FromBase64String(known.Blob))).TrimEnd('=');
            if (!await confirm(new(key,previous),token).ConfigureAwait(false)) return false;
            token.ThrowIfCancellationRequested();
            var updated = new Registry(1,registry.Entries.Where(e => e != known).Append(new(host,key.Port,Convert.ToBase64String(key.Blob))).ToArray());
            file.Write(JsonSerializer.SerializeToUtf8Bytes(updated)); registry = updated; return true;
        }
        finally { gate.Release(); }
    }
    public void Dispose() => file.Dispose();
}
