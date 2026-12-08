using System.Net;
using System.Security.Cryptography;
using System.Text.Json;
using Ion.Updates;

static class UpdateDownloadChecks
{
    public static async Task<int> Run()
    {
        using var key = RSA.Create(3072);
        var publicKey = Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());
        var payload = new byte[] { 1, 2, 3, 4, 5 };
        var architecture = ReleaseUpdate.Architecture;
        var manifest = new UpdateManifest("owner/Ion", "1.2.3.4", architecture,
            $"https://github.com/owner/Ion/releases/download/v1.2.3/Ion-v1.2.3-windows-{architecture}.zip",
            payload.Length, Convert.ToHexString(SHA256.HashData(payload)));
        int checks = 0;
        async Task<DownloadedUpdate?> Fetch(UpdateManifest value, byte[] archive, Version current,
            bool badSignature = false, bool stall = false, int status = 200, int extraMetadata = 0,
            CancellationToken token = default, IProgress<double>? progress = null)
        {
            var json = JsonSerializer.SerializeToUtf8Bytes(value);
            var signature = key.SignData(json, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
            if (badSignature) signature[0] ^= 1;
            using var client = new HttpClient(new Handler((request, cancellation) =>
            {
                byte[] body;
                if (request.RequestUri!.AbsoluteUri.EndsWith(".json")) body = extraMetadata > 0 ? new byte[extraMetadata] : json;
                else if (request.RequestUri.AbsoluteUri.EndsWith(".sig"))
                {
                    if (!request.RequestUri.AbsoluteUri.Contains("/releases/download/v1.2.3/")) throw new Exception("Signature was not pinned to a release");
                    body = signature;
                }
                else body = archive;
                var response = new HttpResponseMessage((HttpStatusCode)status);
                response.Content = stall && request.RequestUri.AbsoluteUri.EndsWith(".zip")
                    ? new StreamContent(new StallingStream()) : new ByteArrayContent(body);
                return Task.FromResult(response);
            }));
            return await ReleaseUpdate.Download(client, "owner/Ion", publicKey, architecture, current, progress, token, TimeSpan.FromMilliseconds(stall ? 80 : 10000));
        }
        // A version check must never request the archive or create a download.
        var signedJson = JsonSerializer.SerializeToUtf8Bytes(manifest);
        var signedBytes = key.SignData(signedJson, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
        int archiveRequests = 0;
        using var checkingClient = new HttpClient(new Handler((request, cancellation) =>
        {
            var url = request.RequestUri!.AbsoluteUri;
            if (url.EndsWith(".zip")) { archiveRequests++; throw new Exception("Check downloaded the archive"); }
            return Task.FromResult(new HttpResponseMessage(HttpStatusCode.OK) { Content = new ByteArrayContent(url.EndsWith(".json") ? signedJson : signedBytes) });
        }));
        var offered = await ReleaseUpdate.Check(checkingClient, "owner/Ion", publicKey, architecture, new(1, 0, 0, 0), default);
        if (offered?.Manifest != manifest || archiveRequests != 0) throw new Exception("Metadata-only check failed"); checks++;
        if (await ReleaseUpdate.Check(checkingClient, "owner/Ion", publicKey, architecture, new(1, 2, 3, 4), default) != null) throw new Exception("Equal version offered"); checks++;

        async Task Reject(Func<Task<DownloadedUpdate?>> operation, Type expected)
        {
            var before = Directory.GetDirectories(Path.GetTempPath(), "Ion-Update-*").ToHashSet();
            try { var downloaded = await operation(); if (downloaded != null) Directory.Delete(downloaded.Directory, true); }
            catch (Exception error) when (expected.IsAssignableFrom(error.GetType()))
            {
                if (Directory.GetDirectories(Path.GetTempPath(), "Ion-Update-*").Except(before).Any()) throw new Exception("Failed download left temporary files");
                checks++; return;
            }
            throw new Exception("Expected rejection: " + expected.Name);
        }
        var downloaded = await Fetch(manifest, payload, new Version(1, 0, 0, 0));
        if (downloaded == null || !File.ReadAllBytes(Path.Combine(downloaded.Directory, "update.zip")).SequenceEqual(payload)) throw new Exception("Download mismatch");
        var cacheRoot = Path.Combine(Path.GetTempPath(), "ion-cache-check-" + Guid.NewGuid().ToString("N"));
        try
        {
            var cached = UpdateCache.Save(cacheRoot, downloaded);
            Directory.Delete(downloaded.Directory, true); // The cache must survive losing the download/old process.
            if (UpdateCache.Restore(cacheRoot, new(1, 0, 0, 0), "owner/Ion", publicKey, architecture)?.Manifest != manifest)
                throw new Exception("Cached update was not restored"); checks++;
            if (UpdateCache.Restore(cacheRoot, new(1, 2, 3, 4), "owner/Ion", publicKey, architecture) != null)
                throw new Exception("Cached equal version was offered"); checks++;
            if (UpdateCache.Restore(cacheRoot, new(1, 0, 0, 0), "other/repo", publicKey, architecture) != null)
                throw new Exception("Foreign cached update was offered"); checks++;
            File.WriteAllBytes(Path.Combine(cached.Directory, "update.zip"), [5, 4, 3, 2, 1]);
            if (UpdateCache.Restore(cacheRoot, new(1, 0, 0, 0), "owner/Ion", publicKey, architecture) != null)
                throw new Exception("Corrupt cached update was offered"); checks++;
            File.WriteAllBytes(Path.Combine(cached.Directory, "update.zip"), payload);
            File.WriteAllBytes(Path.Combine(cached.Directory, "manifest.sig"), new byte[signedBytes.Length]);
            if (UpdateCache.Restore(cacheRoot, new(1, 0, 0, 0), "owner/Ion", publicKey, architecture) != null)
                throw new Exception("Unsigned cached update was offered"); checks++;
            var otherInstallation = UpdateCache.ForInstallation(cacheRoot, Path.Combine(cacheRoot, "other-app"));
            if (otherInstallation == UpdateCache.ForInstallation(cacheRoot, Path.Combine(cacheRoot, "app")))
                throw new Exception("Installations share a cache"); checks++;
        }
        finally { Directory.Delete(cacheRoot, true); }
        checks++;
        if (await Fetch(manifest, [], new Version(1, 2, 3, 4)) != null) throw new Exception("Offered an equal version"); checks++;
        if (await Fetch(manifest, [], new Version(2, 0, 0, 0)) != null) throw new Exception("Offered a downgrade"); checks++;
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), badSignature: true), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest with { Architecture = "other" }, payload, new(1, 0, 0, 0)), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest with { Url = "https://example.com/evil.zip" }, payload, new(1, 0, 0, 0)), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest, [1, 2], new(1, 0, 0, 0)), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest, [1, 2, 3, 4, 5, 6], new(1, 0, 0, 0)), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest, [5, 4, 3, 2, 1], new(1, 0, 0, 0)), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), extraMetadata: 65537), typeof(InvalidDataException));
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), status: 404), typeof(HttpRequestException));
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), stall: true), typeof(OperationCanceledException));
        using var cancelled = new CancellationTokenSource(); cancelled.Cancel();
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), token: cancelled.Token), typeof(OperationCanceledException));
        using var duringDownload = new CancellationTokenSource();
        await Reject(() => Fetch(manifest, payload, new(1, 0, 0, 0), token: duringDownload.Token,
            progress: new ImmediateProgress(() => duringDownload.Cancel())), typeof(OperationCanceledException));
        return checks;
    }
    sealed class ImmediateProgress(Action action) : IProgress<double> { public void Report(double value) => action(); }
    sealed class Handler(Func<HttpRequestMessage, CancellationToken, Task<HttpResponseMessage>> send) : HttpMessageHandler
    { protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellation) => send(request, cancellation); }
    sealed class StallingStream : Stream
    {
        public override bool CanRead => true; public override bool CanSeek => false; public override bool CanWrite => false;
        public override long Length => throw new NotSupportedException(); public override long Position { get => throw new NotSupportedException(); set => throw new NotSupportedException(); }
        public override void Flush() { } public override int Read(byte[] b, int o, int c) => throw new NotSupportedException();
        public override long Seek(long o, SeekOrigin s) => throw new NotSupportedException(); public override void SetLength(long l) => throw new NotSupportedException();
        public override void Write(byte[] b, int o, int c) => throw new NotSupportedException();
        public override async ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellation = default)
        { await Task.Delay(Timeout.Infinite, cancellation); return 0; }
    }
}
