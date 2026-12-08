using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Ion.Updates;

public sealed record UpdateManifest(string Repository, string Version, string Architecture, string Url, long Size, string Sha256);
public sealed record AvailableUpdate(UpdateManifest Manifest, byte[] Json, byte[] Signature);
public enum UpdatePhase { Downloading, Verifying }
public sealed record UpdateProgress(UpdatePhase Phase, long Bytes, long Total, double BytesPerSecond);
public sealed record DownloadedUpdate(string Directory, UpdateManifest Manifest);

// Shared by the UI and the detached installer: both independently verify signed metadata.
public static class ReleaseUpdate
{
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(15) };
    public static string Metadata(string name) => Assembly.GetExecutingAssembly()
        .GetCustomAttributes<AssemblyMetadataAttribute>().FirstOrDefault(a => a.Key == name)?.Value ?? "";
    public static string Repository => Metadata("IonUpdateRepository");
    public static string PublicKey => Metadata("IonUpdatePublicKey");
    public static string Architecture => RuntimeInformation.ProcessArchitecture switch
    { System.Runtime.InteropServices.Architecture.X64 => "x64", System.Runtime.InteropServices.Architecture.Arm64 => "arm64", _ => throw new PlatformNotSupportedException() };
    internal static bool ValidRepository(string repository) =>
        Regex.IsMatch(repository, @"\A[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+\z") &&
        !repository.Split('/').Any(part => part is "." or "..");
    public static bool Configured => ValidRepository(Repository) && PublicKey.Length > 0;

    public static UpdateManifest Verify(byte[] json, byte[] signature, string repository, string publicKey, string architecture)
    {
        using var rsa = RSA.Create();
        var publicBytes = Convert.FromBase64String(publicKey);
        rsa.ImportSubjectPublicKeyInfo(publicBytes, out var consumed);
        if (consumed != publicBytes.Length) throw new InvalidDataException("Invalid public key encoding.");
        if (rsa.KeySize < 3072 || !rsa.VerifyData(json, signature, HashAlgorithmName.SHA256, RSASignaturePadding.Pss))
            throw new InvalidDataException("Invalid update signature.");
        var manifest = JsonSerializer.Deserialize<UpdateManifest>(json, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
            ?? throw new InvalidDataException("Missing update manifest.");
        var prefix = $"https://github.com/{repository}/releases/download/";
        if (manifest.Repository != repository || manifest.Architecture != architecture ||
            !Version.TryParse(manifest.Version, out _) || manifest.Size <= 0 || manifest.Size > 2L * 1024 * 1024 * 1024 ||
            !Regex.IsMatch(manifest.Sha256 ?? "", @"\A[0-9a-fA-F]{64}\z") ||
            !Uri.TryCreate(manifest.Url, UriKind.Absolute, out var url) || !url.AbsoluteUri.StartsWith(prefix, StringComparison.Ordinal) ||
            url.Query.Length != 0 || url.Fragment.Length != 0 || !url.AbsolutePath.EndsWith(".zip", StringComparison.Ordinal))
            throw new InvalidDataException("Invalid update metadata or architecture.");
        _ = SignatureURL(manifest, repository, architecture);
        return manifest;
    }

    internal static string SignatureURL(UpdateManifest manifest, string repository, string architecture)
    {
        if (!ValidRepository(repository) ||
            architecture is not ("x64" or "arm64") || !Version.TryParse(manifest.Version, out var version) ||
            version.Build < 0 || version.Revision < 0 || new[] { version.Major, version.Minor, version.Build, version.Revision }.Any(value => value >= 65535))
            throw new InvalidDataException("Invalid stable update version.");
        var tag = $"v{version.Major}.{version.Minor}.{version.Build}";
        var prefix = $"https://github.com/{repository}/releases/download/{tag}/";
        if (manifest.Url != prefix + $"Ion-{tag}-windows-{architecture}.zip")
            throw new InvalidDataException("Update URL does not match the release version and architecture.");
        return prefix + $"windows-{architecture}.sig";
    }

    static async Task<byte[]> ReadLimited(HttpClient client, string url, int limit, CancellationToken cancellation)
    {
        using var response = await GetResponse(client, url, cancellation);
        response.EnsureSuccessStatusCode();
        await using var input = await response.Content.ReadAsStreamAsync(cancellation);
        using var output = new MemoryStream();
        var buffer = new byte[8192]; int count;
        while ((count = await ReadWithDeadline(input, buffer, cancellation)) > 0)
        { if (output.Length + count > limit) throw new InvalidDataException("Metadata is too large."); output.Write(buffer, 0, count); }
        return output.ToArray();
    }

    // Header and idle deadlines are independent of the overall download deadline.
    static async Task<HttpResponseMessage> GetResponse(HttpClient client, string url, CancellationToken cancellation)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromSeconds(30));
        return await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, deadline.Token).ConfigureAwait(false);
    }

    static async ValueTask<int> ReadWithDeadline(Stream stream, Memory<byte> buffer, CancellationToken cancellation)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromSeconds(30));
        return await stream.ReadAsync(buffer, deadline.Token).ConfigureAwait(false);
    }

    public static Task<AvailableUpdate?> Check(Version current, CancellationToken cancellation)
    {
        if (!Configured) throw new InvalidOperationException("Online updates are unavailable in this build.");
        return Check(Http, Repository, PublicKey, Architecture, current, cancellation);
    }

    internal static async Task<AvailableUpdate?> Check(HttpClient client, string repository, string publicKey,
        string architecture, Version current, CancellationToken cancellation)
    {
        if (!ValidRepository(repository)) throw new InvalidDataException("Invalid update repository.");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromSeconds(30));
        var prefix = $"https://github.com/{repository}/releases/latest/download/windows-{architecture}";
        var json = await ReadLimited(client, prefix + ".json", 65536, deadline.Token).ConfigureAwait(false);
        var candidate = JsonSerializer.Deserialize<UpdateManifest>(json, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
            ?? throw new InvalidDataException("Missing update manifest.");
        // Pin signatures to the candidate's immutable release, even if latest changes.
        var signature = await ReadLimited(client, SignatureURL(candidate, repository, architecture), 4096, deadline.Token).ConfigureAwait(false);
        var manifest = Verify(json, signature, repository, publicKey, architecture);
        return Version.Parse(manifest.Version) <= current ? null : new(manifest, json, signature);
    }

    // Retained for the portable updater's interoperability and transport checks.
    public static Task<DownloadedUpdate?> Download(Version current, IProgress<double>? progress, CancellationToken cancellation)
    {
        if (!Configured) throw new InvalidOperationException("Online updates are unavailable in this build.");
        return Download(Http, Repository, PublicKey, Architecture, current, progress, cancellation);
    }

    internal static async Task<DownloadedUpdate?> Download(HttpClient client, string repository, string publicKey,
        string architecture, Version current, IProgress<double>? progress, CancellationToken cancellation, TimeSpan? timeout = null)
    {
        var available = await Check(client, repository, publicKey, architecture, current, cancellation);
        return available == null ? null : await DownloadAvailable(client, available, repository, publicKey, architecture,
            new FractionProgress(progress), cancellation, timeout);
    }

    sealed class FractionProgress(IProgress<double>? target) : IProgress<UpdateProgress>
    { public void Report(UpdateProgress value) { if (value.Phase == UpdatePhase.Downloading) target?.Report((double)value.Bytes / value.Total); } }

    public static Task<DownloadedUpdate> DownloadAvailable(AvailableUpdate available, IProgress<UpdateProgress>? progress, CancellationToken cancellation)
        => DownloadAvailable(Http, available, Repository, PublicKey, Architecture, progress, cancellation);

    internal static async Task<DownloadedUpdate> DownloadAvailable(HttpClient client, AvailableUpdate available, string repository,
        string publicKey, string architecture, IProgress<UpdateProgress>? progress, CancellationToken cancellation, TimeSpan? timeout = null)
    {
        var manifest = Verify(available.Json, available.Signature, repository, publicKey, architecture);
        if (manifest != available.Manifest) throw new InvalidDataException("Update metadata changed after checking.");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(timeout ?? TimeSpan.FromMinutes(15));
        cancellation = deadline.Token;
        var directory = Path.Combine(Path.GetTempPath(), "Ion-Update-" + Guid.NewGuid().ToString("N"));
        System.IO.Directory.CreateDirectory(directory);
        try
        {
            await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.json"), available.Json, cancellation);
            await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.sig"), available.Signature, cancellation);
            progress?.Report(new(UpdatePhase.Downloading, 0, manifest.Size, 0));
            using var response = await GetResponse(client, manifest.Url, cancellation).ConfigureAwait(false);
            var watch = System.Diagnostics.Stopwatch.StartNew();
            var lastReport = TimeSpan.Zero;
            response.EnsureSuccessStatusCode();
            await using (var input = await response.Content.ReadAsStreamAsync(cancellation))
            await using (var output = new FileStream(Path.Combine(directory, "update.zip"), FileMode.CreateNew))
            {
                var buffer = new byte[131072]; long total = 0; int count;
                while ((count = await ReadWithDeadline(input, buffer, cancellation)) > 0)
                {
                    total += count;
                    if (total > manifest.Size) throw new InvalidDataException("Update exceeds declared size.");
                    await output.WriteAsync(buffer.AsMemory(0, count), cancellation);
                    if (watch.Elapsed - lastReport >= TimeSpan.FromMilliseconds(200) || total == manifest.Size)
                    {
                        progress?.Report(new(UpdatePhase.Downloading, total, manifest.Size, total / Math.Max(.001, watch.Elapsed.TotalSeconds)));
                        lastReport = watch.Elapsed;
                    }
                }
                if (total != manifest.Size) throw new InvalidDataException("Incomplete update download.");
            }
            cancellation.ThrowIfCancellationRequested();
            progress?.Report(new(UpdatePhase.Verifying, manifest.Size, manifest.Size, 0));
            await VerifyArchiveAsync(directory, manifest, cancellation);
            cancellation.ThrowIfCancellationRequested();
            return new(directory, manifest);
        }
        catch
        {
            try { System.IO.Directory.Delete(directory, true); } catch (IOException) { } catch (UnauthorizedAccessException) { }
            throw;
        }
    }

    static async Task VerifyArchiveAsync(string directory, UpdateManifest manifest, CancellationToken cancellation)
    {
        await using var file = new FileStream(Path.Combine(directory, "update.zip"), FileMode.Open, FileAccess.Read, FileShare.Read,
            131072, FileOptions.Asynchronous | FileOptions.SequentialScan);
        if (file.Length != manifest.Size ||
            !Convert.ToHexString(await SHA256.HashDataAsync(file, cancellation).ConfigureAwait(false)).Equals(manifest.Sha256, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Update archive checksum mismatch.");
    }

    public static void VerifyArchive(string directory, UpdateManifest manifest)
    {
        using var file = File.OpenRead(Path.Combine(directory, "update.zip"));
        if (file.Length != manifest.Size || !Convert.ToHexString(SHA256.HashData(file)).Equals(manifest.Sha256, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Update archive checksum mismatch.");
    }
}
