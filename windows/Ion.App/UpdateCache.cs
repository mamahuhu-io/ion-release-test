using System.Security.Cryptography;
using System.Text;
using System.Text.RegularExpressions;

namespace Ion.Updates;

// Cache only signed metadata and the archive. Helpers and handoff files always
// use a new temporary directory, so a cancelled install can be retried safely.
public static class UpdateCache
{
    public static string ForInstallation(string data, string installation)
    {
        var identity = Path.TrimEndingDirectorySeparator(Path.GetFullPath(installation)).ToUpperInvariant();
        return Path.Combine(data, "updates", Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(identity)))[..16]);
    }

    static void Regular(string path)
    {
        if ((File.GetAttributes(path) & FileAttributes.ReparsePoint) != 0)
            throw new InvalidDataException("Update cache contains a link.");
    }

    public static DownloadedUpdate? Restore(string root, Version current, string repository, string publicKey, string architecture)
    {
        if (!Directory.Exists(root)) return null;
        Regular(root);
        DownloadedUpdate? newest = null;
        foreach (var directory in Directory.EnumerateDirectories(root).Take(32))
        {
            if (!Regex.IsMatch(Path.GetFileName(directory), @"\A[0-9A-F]{64}\z")) continue;
            try
            {
                Regular(directory);
                var json = Path.Combine(directory, "manifest.json");
                var signature = Path.Combine(directory, "manifest.sig");
                var archive = Path.Combine(directory, "update.zip");
                foreach (var file in new[] { json, signature, archive }) Regular(file);
                if (new FileInfo(json).Length > 65536 || new FileInfo(signature).Length > 4096) continue;
                var manifest = ReleaseUpdate.Verify(File.ReadAllBytes(json), File.ReadAllBytes(signature), repository, publicKey, architecture);
                if (Version.Parse(manifest.Version) <= current || newest != null && Version.Parse(manifest.Version) <= Version.Parse(newest.Manifest.Version)) continue;
                ReleaseUpdate.VerifyArchive(directory, manifest);
                newest = new(directory, manifest);
            }
            catch (Exception error) when (error is InvalidDataException or IOException or UnauthorizedAccessException or System.Text.Json.JsonException or CryptographicException or FormatException or ArgumentException)
            { /* A missing, partial, tampered or obsolete cache is never offered. */ }
        }
        return newest;
    }

    public static DownloadedUpdate Save(string root, DownloadedUpdate update, CancellationToken cancellation = default)
    {
        Directory.CreateDirectory(root);
        Regular(root);
        var destination = Path.Combine(root, update.Manifest.Sha256.ToUpperInvariant());
        if (!Regex.IsMatch(Path.GetFileName(destination), @"\A[0-9A-F]{64}\z")) throw new InvalidDataException("Invalid cache identity.");
        var incoming = Path.Combine(root, "incoming-" + Guid.NewGuid().ToString("N"));
        Directory.CreateDirectory(incoming);
        try
        {
            foreach (var file in new[] { "manifest.json", "manifest.sig", "update.zip" })
            {
                cancellation.ThrowIfCancellationRequested();
                using var input = File.OpenRead(Path.Combine(update.Directory, file));
                using var output = new FileStream(Path.Combine(incoming, file), FileMode.CreateNew);
                input.CopyToAsync(output, cancellation).GetAwaiter().GetResult();
            }
            ReleaseUpdate.VerifyArchive(incoming, update.Manifest);
            if (Directory.Exists(destination)) { Regular(destination); Directory.Delete(destination, true); }
            cancellation.ThrowIfCancellationRequested();
            Directory.Move(incoming, destination);
            // Only this cache's hash-named packages are owned here. Handoff runs
            // from a separate temporary copy, so pruning cannot disrupt install.
            foreach (var old in Directory.EnumerateDirectories(root))
            {
                if (old == destination || !Regex.IsMatch(Path.GetFileName(old), @"\A[0-9A-F]{64}\z")) continue;
                try { Regular(old); Directory.Delete(old, true); }
                catch (Exception error) when (error is IOException or UnauthorizedAccessException or InvalidDataException) { }
            }
            return new(destination, update.Manifest);
        }
        finally { if (Directory.Exists(incoming)) Directory.Delete(incoming, true); }
    }
}
