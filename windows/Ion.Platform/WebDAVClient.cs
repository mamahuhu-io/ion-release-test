using System.Net;
using System.Text.Json;
using NativeDAVAction = Ion.NativeBridge.DAVAction;
using WebDAVOperation = Ion.NativeBridge.WebDAVOperation;
using WebDAVABIException = Ion.NativeBridge.WebDAVABIException;
using System.Text;

namespace Ion.Platform;

public sealed class SyncFailure(string code, int? retryAfter = null) : IOException(MessageFor(code))
{
    public string Code { get; } = code;
    public int? RetryAfter { get; } = retryAfter;
    static string MessageFor(string code) => code switch
    {
        "password_review" => UILanguage.L("请先验证所选一侧的保险库密码或恢复密钥。","Validate the selected vault password or recovery key first."),
        "authentication" => UILanguage.L("WebDAV 认证失败，请检查用户名和凭据。","WebDAV authentication failed; check username and credentials."),
        "permission" => UILanguage.L("WebDAV 拒绝访问；本机数据已保留。","WebDAV denied access; local data retained."),
        "quota" => UILanguage.L("WebDAV 空间不足；本机修改已保留。","WebDAV quota exceeded; local edits retained."),
        "rate_limited" or "service_unavailable" => UILanguage.L("WebDAV 暂不可用；稍后重试，本机修改已保留。","WebDAV temporarily unavailable; retry later. Local edits retained."),
        "tls" => UILanguage.L("WebDAV TLS 证书或安全连接验证失败，请检查服务器证书和最终 HTTPS 地址。","WebDAV TLS certificate or secure connection verification failed; check the certificate and final HTTPS URL."),
        "offline" => UILanguage.L("网络不可用；本机修改已保留，联网后重试。","Network unavailable; local edits retained. Retry when online."),
        "timeout" => UILanguage.L("同步超时，远端可能已写入；已保留待同步状态，下次先核对。","Sync timed out; the remote write may have completed. Pending state retained for reconciliation."),
        "remote_changed" => UILanguage.L("远端发生变化；本机修改已保留，请重新同步或预览。","Remote changed; local edits retained. Sync or preview again."),
        "write_locked" => UILanguage.L("WebDAV 写入已锁定。请先重试；如果持续锁定，请联系服务管理员。本机修改已保留。","WebDAV writes are locked. Retry first; if the lock persists, contact the server administrator. Local edits are retained."),
        "local_changed" => UILanguage.L("本机保险库或预览已变化，请重新操作。","Local vault or preview changed; try again."),
        "target_changed" => UILanguage.L("同步目标或账号发生变化；操作已停止。","Sync target or account changed; operation stopped."),
        "conflicts" => UILanguage.L("存在并发修改，请逐项选择本机或远端后重试。","Concurrent changes; choose local or remote for each conflict and retry."),
        "missing" => UILanguage.L("已关联的远端保险库不存在；停止自动重建以保留原有数据。","Linked remote vault missing; automatic recreation stopped to preserve data."),
        "different_vault" => UILanguage.L("目标包含另一个保险库；请使用加入预览，不会直接覆盖。","Target contains another vault; use join preview. No direct overwrite."),
        "unsafe_conditions" or "unsafe_create" or "unsafe_replace" => UILanguage.L("服务未通过条件写保护验证，已阻止保险库写入。","Conditional write protection failed; vault writes blocked."),
        _ => UILanguage.L("同步数据或服务不受支持；本机数据已保留。","Unsupported sync data or service; local data retained.")
    };
}
public sealed record WebDAVProfile(Guid Id, string Endpoint, string Username, string Directory, string Namespace)
{
    public WebDAVTarget Target() => new(this);
}
public sealed class WebDAVTarget
{
    public WebDAVProfile Profile { get; }
    public Uri Base { get; }
    public Uri Container => new(Base,"IonVault/");
    public Uri Folder => new(Container,Profile.Namespace+"/");
    public Uri Vault => new(Folder,"personal-vault.enc");
    public string Binding { get; }
    internal byte[] WireTarget { get; }

    public WebDAVTarget(WebDAVProfile profile)
    {
        Profile = profile;
        WireTarget = JsonSerializer.SerializeToUtf8Bytes(new
        {
            version = 1, policy = "canonical-v1", provider = SSHSyncCodec.Provider,
            profile_id = profile.Id, endpoint = profile.Endpoint, directory = profile.Directory,
            username = profile.Username, @namespace = profile.Namespace, authentication = "password"
        });
        try
        {
            using var operation = new WebDAVOperation(2, WireTarget);
            var (baseUrl, binding) = operation.TargetInfo();
            Base = new Uri(baseUrl, UriKind.Absolute);
            Binding = binding;
        }
        catch (WebDAVABIException e) when (e.Code == 1)
        {
            throw new SyncFailure("invalid");
        }
    }
}
internal sealed record DAVResponse(int Status, byte[] Body, Dictionary<string,string> Headers);
internal interface IDAVTransport : IDisposable { Task<DAVResponse> Send(HttpRequestMessage request,int limit,CancellationToken token); }
// Used by the existing loopback acceptance fixtures only.
internal static class HTTPSDAVTransport
{
    internal static async Task<DAVResponse> ReadResponse(HttpClient client,HttpRequestMessage request,int limit,CancellationToken token)
    {
        using var response=await client.SendAsync(request,HttpCompletionOption.ResponseHeadersRead,token).ConfigureAwait(false);
        if(response.Content.Headers.ContentLength>limit)throw new SyncFailure("invalid");
        using var input=await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);using var output=new MemoryStream();byte[] buffer=new byte[16384];
        int read;while((read=await input.ReadAsync(buffer,token).ConfigureAwait(false))>0){if(output.Length+read>limit)throw new SyncFailure("invalid");output.Write(buffer,0,read);}
        var headers=response.Headers.Concat(response.Content.Headers).ToDictionary(p=>p.Key.ToLowerInvariant(),p=>string.Join(",",p.Value),StringComparer.Ordinal);
        return new((int)response.StatusCode,output.ToArray(),headers);
    }
}

public sealed class DAVRevision
{
    internal byte[] Wire { get; }
    public string ETag { get; }

    internal DAVRevision(byte[] wire, string binding)
    {
        var value = SSHSyncCodec.Parse(wire);
        SSHSyncCodec.Keys(value, "version", "target", "etag");
        if (value.Count != 3 || value["version"]?.GetValue<int>() != 1 ||
            SSHSyncCodec.Text(value["target"]) != binding || SSHSyncCodec.Text(value["etag"]).Length == 0)
            throw new SyncFailure("invalid");
        Wire = wire;
        ETag = SSHSyncCodec.Text(value["etag"]);
    }
}

public sealed record DAVRemote(ReadOnlyMemory<byte> Bytes, DAVRevision Revision)
{
    public string ETag => Revision.ETag;
}

/// Windows vault facade for the shared WebDAV protocol and target identity.
public sealed class WebDAVClient : IDisposable
{
    const uint Probe = 1, Fetch = 2, Save = 3;
    const uint RemotePresent = 1;
    readonly SharedWebDAVClient client;
    readonly string password;
    public WebDAVTarget Target { get; }

    public WebDAVClient(WebDAVProfile profile, string password) : this(profile, password, null) { }

    internal WebDAVClient(WebDAVProfile profile, string password, IDAVTransport? transport)
    {
        try
        {
            Target = profile.Target();
            if (Encoding.UTF8.GetByteCount(password) is 0 or > 4096 || password.Contains('\0'))
                throw new SyncFailure("authentication");
            this.password = password;
            client = transport == null ? new SharedWebDAVClient() : new SharedWebDAVClient(new FixtureHandler(transport));
        }
        catch
        {
            transport?.Dispose();
            throw;
        }
    }

    public async Task ProbeAsync(CancellationToken token = default) =>
        _ = await RunAsync(Probe, token).ConfigureAwait(false);

    public async Task<DAVRemote?> FetchAsync(CancellationToken token = default)
    {
        var result = await RunAsync(Fetch, token).ConfigureAwait(false);
        if ((result.Flags & RemotePresent) == 0)
        {
            if (!result.Body.IsEmpty || result.Revision.Length != 0) throw new SyncFailure("invalid");
            return null;
        }
        if (result.Body.IsEmpty) throw new SyncFailure("invalid");
        return new DAVRemote(result.Body, new DAVRevision(result.Revision, Target.Binding));
    }

    public async Task<DAVRevision> SaveAsync(byte[] bytes, DAVRevision? replacing, CancellationToken token = default)
    {
        var result = await RunAsync(Save, token, bytes, replacing?.Wire).ConfigureAwait(false);
        return new DAVRevision(result.Revision, Target.Binding);
    }

    async Task<NativeDAVAction> RunAsync(uint kind, CancellationToken token, byte[]? bytes = null, byte[]? revision = null)
    {
        token.ThrowIfCancellationRequested();
        NativeDAVAction result;
        try
        {
            result = await client.RunAsync(kind, Target.WireTarget, Target.Profile.Username, password, bytes, revision, token)
                .ConfigureAwait(false);
        }
        catch (WebDAVABIException e) when (e.Code == 1)
        {
            throw new SyncFailure("invalid");
        }
        token.ThrowIfCancellationRequested();
        if (result.ErrorCode == "cancelled") throw new OperationCanceledException(token);
        if (result.ErrorCode.Length != 0)
            throw new SyncFailure(result.ErrorCode, result.RetryAfterSeconds == 0 ? null : (int)result.RetryAfterSeconds);
        return result;
    }

    public void Dispose() => client.Dispose();

    // Keeps the existing injectable fixture transport on the same Zig path.
    sealed class FixtureHandler(IDAVTransport transport) : HttpMessageHandler
    {
        protected override async Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken token)
        {
            request.Options.TryGetValue(SharedWebDAVClient.ResponseLimit, out int limit);
            // The outer HttpClient has already marked its request as sent.
            using var copy = new HttpRequestMessage(request.Method, request.RequestUri) { Content = request.Content };
            foreach (var (key, value) in request.Headers) copy.Headers.TryAddWithoutValidation(key, value);
            DAVResponse result;
            try { result = await transport.Send(copy, limit, token).ConfigureAwait(false); }
            finally { copy.Content = null; } // The outer request owns the content.
            var response = new HttpResponseMessage((HttpStatusCode)result.Status) { Content = new ByteArrayContent(result.Body) };
            foreach (var (key, value) in result.Headers)
                if (!response.Headers.TryAddWithoutValidation(key, value))
                    response.Content.Headers.TryAddWithoutValidation(key, value);
            return response;
        }

        protected override void Dispose(bool disposing)
        {
            if (disposing) transport.Dispose();
            base.Dispose(disposing);
        }
    }
}
