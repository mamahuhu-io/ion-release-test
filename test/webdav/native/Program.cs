using System.Net;
using System.Net.Security;
using System.Net.Sockets;
using System.Security.Cryptography.X509Certificates;
using System.Text;
using System.Text.Json;
using Ion.Platform;

if (args[0] == "--lifecycle")
{
    var target = JsonSerializer.SerializeToUtf8Bytes(new { version = 1, policy = "canonical-v1", profile_id = "79dc087b-1fa9-4ebb-a903-8a91a74d9025", directory = "/", provider = "io.mamahuhu.ion.sync.webdav",
        endpoint = "https://localhost:9/dav/", username = "user", @namespace = "production", authentication = "password" });
    for (int i = 0; i < 100; i++)
    {
        using var client = new SharedWebDAVClient();
        var result = await client.RunAsync(2, target, "user", "test", cancellation: new CancellationToken(true));
        if (result.ErrorCode != "cancelled" || result.Flags != 0) throw new Exception("Cancellation failed");
    }
    Console.WriteLine("PASS 100 pre-cancelled operations and disposal");
    return;
}

var rows = JsonDocument.Parse(File.ReadAllBytes(args[0])).RootElement;
var results = new List<object>();
using var process = System.Diagnostics.Process.GetCurrentProcess();
long baseline = process.WorkingSet64;
foreach (var row in rows.EnumerateArray())
    results.Add(await SampleAsync(row));
process.Refresh();
Console.Error.WriteLine("process_baseline_rss_bytes=" + baseline);
Console.Error.WriteLine("process_peak_rss_bytes=" + process.PeakWorkingSet64);
Console.Error.WriteLine("runtime=" + System.Runtime.InteropServices.RuntimeInformation.RuntimeIdentifier);
Console.Error.WriteLine("retained_managed_bytes=" + GC.GetTotalMemory(forceFullCollection: true));
Console.WriteLine(JsonSerializer.Serialize(results));

// Keep the previous large response out of the next operation's async state.
static async Task<object> SampleAsync(JsonElement row)
{
    bool benchmark = row.TryGetProperty("benchmark", out var bench) && bench.GetBoolean();
    var handler = new SocketsHttpHandler { AllowAutoRedirect = false, AutomaticDecompression = DecompressionMethods.None,
        UseCookies = false, UseProxy = false, Credentials = null, MaxResponseHeadersLength = 64 };
    var ca = Environment.GetEnvironmentVariable("ION_DAV_TEST_CA");
    if (benchmark && ca != null && OperatingSystem.IsWindows())
    {
        // The fixture binds only IPv4. Skip localhost's IPv6 fallback without
        // changing the HTTPS authority or the certificate name check.
        handler.ConnectCallback = async (context, cancellation) =>
        {
            if (context.DnsEndPoint.Host != "localhost") throw new InvalidOperationException("Benchmark requires localhost");
            var socket = new Socket(AddressFamily.InterNetwork, SocketType.Stream, ProtocolType.Tcp) { NoDelay = true };
            try
            {
                await socket.ConnectAsync(IPAddress.Loopback, context.DnsEndPoint.Port, cancellation);
                return new NetworkStream(socket, ownsSocket: true);
            }
            catch
            {
                socket.Dispose();
                throw;
            }
        };
    }
    using var root = ca != null && !row.GetProperty("id").GetString()!.Contains("untrusted")
        ? X509CertificateLoader.LoadCertificate(File.ReadAllBytes(ca)) : null;
    if (root != null)
    {
        handler.SslOptions.RemoteCertificateValidationCallback = (_, certificate, _, errors) =>
        {
            if (errors.HasFlag(SslPolicyErrors.RemoteCertificateNameMismatch) || certificate == null) return false;
            using var chain = new X509Chain();
            chain.ChainPolicy.TrustMode = X509ChainTrustMode.CustomRootTrust;
            chain.ChainPolicy.CustomTrustStore.Add(root);
            chain.ChainPolicy.RevocationMode = X509RevocationMode.NoCheck;
            using var leaf = new X509Certificate2(certificate);
            return chain.Build(leaf);
        };
    }
    using var client = new SharedWebDAVClient(handler);
    using var cancellation = new CancellationTokenSource();
    if (row.TryGetProperty("cancel", out var cancel) && cancel.GetBoolean()) cancellation.CancelAfter(100);
    var kind = row.GetProperty("kind").GetUInt32();
    byte[] ciphertext = row.TryGetProperty("ciphertext", out var input) ? input.GetBytesFromBase64() : Encoding.UTF8.GetBytes("ciphertext");
    var start = System.Diagnostics.Stopwatch.StartNew();
    var reply = await client.RunAsync(kind, Encoding.UTF8.GetBytes(row.GetProperty("target").GetRawText()), "user", row.TryGetProperty("password", out var password) ? password.GetString()! : "test-only",
        kind == 3 ? ciphertext : [],
        Encoding.UTF8.GetBytes(row.GetProperty("revision").GetString()!), cancellation.Token);
    return new { id = row.GetProperty("id").GetString(), error = reply.ErrorCode, flags = reply.Flags,
        body = benchmark ? "" : Convert.ToBase64String(reply.Body.Span), body_bytes = reply.Body.Length, revision = Encoding.UTF8.GetString(reply.Revision), elapsed_ms = start.Elapsed.TotalMilliseconds };
}
