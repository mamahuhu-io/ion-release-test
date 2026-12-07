using System.Net.Http;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Ion.Updates;

public sealed record UpdateManifest(string Repository, string Version, string Architecture, string Url, long Size, string Sha256);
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
        using var response = await client.GetAsync(url, HttpCompletionOption.ResponseHeadersRead, cancellation);
        response.EnsureSuccessStatusCode();
        await using var input = await response.Content.ReadAsStreamAsync(cancellation);
        using var output = new MemoryStream();
        var buffer = new byte[8192]; int count;
        while ((count = await input.ReadAsync(buffer, cancellation)) > 0)
        { if (output.Length + count > limit) throw new InvalidDataException("Metadata is too large."); output.Write(buffer, 0, count); }
        return output.ToArray();
    }

    public static Task<DownloadedUpdate?> Download(Version current, IProgress<double>? progress, CancellationToken cancellation)
    {
        if (!Configured) throw new InvalidOperationException("Online updates are unavailable in this build.");
        return Download(Http, Repository, PublicKey, Architecture, current, progress, cancellation);
    }

    internal static async Task<DownloadedUpdate?> Download(HttpClient client, string repository, string publicKey,
        string architecture, Version current, IProgress<double>? progress, CancellationToken cancellation,
        TimeSpan? timeout = null)
    {
        if (!ValidRepository(repository)) throw new InvalidDataException("Invalid update repository.");
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(timeout ?? TimeSpan.FromMinutes(15));
        cancellation = deadline.Token; // ResponseHeadersRead alone does not time out stalled response bodies.
        var prefix = $"https://github.com/{repository}/releases/latest/download/windows-{architecture}";
        var json = await ReadLimited(client, prefix + ".json", 65536, cancellation);
        // Pin the signature to the immutable release named by the JSON, avoiding a latest-release race.
        var candidate = JsonSerializer.Deserialize<UpdateManifest>(json, new JsonSerializerOptions { PropertyNameCaseInsensitive = true })
            ?? throw new InvalidDataException("Missing update manifest.");
        var signatureURL = SignatureURL(candidate, repository, architecture);
        var signature = await ReadLimited(client, signatureURL, 4096, cancellation);
        var manifest = Verify(json, signature, repository, publicKey, architecture);
        if (Version.Parse(manifest.Version) <= current) return null;
        var directory = Path.Combine(Path.GetTempPath(), "Ion-Update-" + Guid.NewGuid().ToString("N"));
        System.IO.Directory.CreateDirectory(directory);
        try
        {
            await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.json"), json, cancellation);
            await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.sig"), signature, cancellation);
            using var response = await client.GetAsync(manifest.Url, HttpCompletionOption.ResponseHeadersRead, cancellation);
            response.EnsureSuccessStatusCode();
            await using (var input = await response.Content.ReadAsStreamAsync(cancellation))
            await using (var output = new FileStream(Path.Combine(directory, "update.zip"), FileMode.CreateNew))
            {
                var buffer = new byte[131072]; long total = 0; int count;
                while ((count = await input.ReadAsync(buffer, cancellation)) > 0)
                {
                    total += count;
                    if (total > manifest.Size) throw new InvalidDataException("Update exceeds declared size.");
                    await output.WriteAsync(buffer.AsMemory(0, count), cancellation);
                    progress?.Report((double)total / manifest.Size);
                }
                if (total != manifest.Size) throw new InvalidDataException("Incomplete update download.");
            }
            cancellation.ThrowIfCancellationRequested();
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
