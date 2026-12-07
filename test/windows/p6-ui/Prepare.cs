using Ion.Platform;
using System.Security.Cryptography;

[assembly: System.Runtime.Versioning.SupportedOSPlatform("windows")]

// Prepare only an isolated local vault and a disposable peer; the conflict
// decision and password change are made through the real application window.
if (args.Length != 4 || args[0] is not ("seed" or "prepare" or "verify" or "reject-password"))
    throw new ArgumentException("seed|prepare|verify|reject-password <fresh local directory> <fixture HTTPS origin> <synthetic vault password>");
var root = args[1];
var endpoint = new Uri(args[2]);
if (endpoint.Scheme != "https" || endpoint.Port != 58723 || Directory.Exists(root))
    throw new ArgumentException("A fresh folder and the isolated HTTPS fixture are required");
var secret = args[3];
var directory = Environment.GetEnvironmentVariable("ION_P6_TEST_DIRECTORY") ?? "/dav/acceptance/";
if (directory is not ("/dav/acceptance/" or "/dav/acceptance/中文 space/"))
    throw new ArgumentException("Expected a disposable fixture collection");
var profile = new WebDAVProfile(Guid.NewGuid(), endpoint.AbsoluteUri, "fixture", directory, "development");

async Task<SSHVaultService> Configure(string path)
{
    var vault = new SSHVaultService(new AppPaths(path));
    using (var review = await vault.ReviewSyncTargetAsync(profile, "synthetic-password"))
    {
        if (args[0] == "seed" && review.RemoteExists)
            throw new InvalidOperationException("Seeding requires an empty disposable DAV collection");
        await vault.ApplySyncTargetAsync(review, true);
    }
    return vault;
}

if (args[0] == "seed")
{
    using var seed = await Configure(root);
    await seed.CreateAsync(secret);
    await seed.EditAsync(d => d.Upsert(new() {
        Connection = new() { Alias = "p6-fixture", Hostname = "192.0.2.44", User = "fixture" }
    }));
    await seed.EnableSyncAsync();
    await seed.SynchronizeAsync();
    Console.WriteLine("PASS isolated shared vault seeded");
    return;
}

async Task<SSHVaultService> Join(string path)
{
    var vault = await Configure(path);
    using (var join = await vault.PreviewSyncJoinAsync(secret))
        await vault.ConfirmSyncJoinAsync(join);
    return vault;
}

if (args[0] == "reject-password")
{
    using var rejected = await Configure(root);
    try { using var _ = await rejected.PreviewSyncJoinAsync(secret); }
    catch (CryptographicException) when (!rejected.Exists)
    {
        Console.WriteLine("PASS previous vault password rejected");
        return;
    }
    throw new Exception("The previous password was not rejected by vault decryption");
}

using var local = await Join(root);
var record = (await local.SnapshotAsync()).Hosts.Single();
if (args[0] == "verify")
{
    Console.WriteLine("PASS decrypted shared record " + record.Connection.Hostname);
    return;
}
using var peer = await Join(root + "-peer");
await local.EditAsync(d => d.Upsert(record with { Connection = record.Connection with { Hostname = "192.0.2.45" } }));
await peer.EditAsync(d => d.Upsert(record with { Connection = record.Connection with { Hostname = "192.0.2.46" } }));
await peer.SynchronizeAsync();
if ((await peer.SyncStatusAsync()).Pending) throw new Exception("Fixture peer did not commit");
Console.WriteLine("PASS isolated shared vault prepared");
