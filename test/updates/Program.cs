using System.IO.Compression;
using System.Security.Cryptography;
using System.Text.Json;
using Ion.Updates;

if (args.Length == 6 && args[0] == "--audit-installed")
{
    if (!OperatingSystem.IsWindows()) throw new PlatformNotSupportedException();
    var installedRoot = Path.GetFullPath(args[1]);
    var payload = Path.Combine(installedRoot, "app");
    UpdateArchive.ValidateInstallation(payload);
    ReleaseArtifact.VerifyDirectory(payload, args[2], args[3], args[4], args[5]);
    if (!File.Exists(Path.Combine(installedRoot, "unins000.exe")) || !File.Exists(Path.Combine(installedRoot, "ion-user-installation.ini")))
        throw new Exception("Installer-owned files are missing from the stable root");
    using var hive = Microsoft.Win32.RegistryKey.OpenBaseKey(Microsoft.Win32.RegistryHive.CurrentUser, Microsoft.Win32.RegistryView.Registry64);
    using var registration = hive.OpenSubKey(UserInstallation.RegistrationKey(args[5]), writable: true);
    if (registration?.GetValue("DisplayVersion") as string != args[4]) throw new Exception("Installed version registration mismatch");
    registration.SetValue("DisplayVersion", "0.0.0.0");
    UserInstallation.UpdateVersion(payload, args[4], args[5]);
    if (registration.GetValue("DisplayVersion") as string != args[4]) throw new Exception("Online version registration refresh failed");
    Console.WriteLine("PASS installed payload, stable uninstall files and current-user version registration"); return;
}

if (args.Length == 4 && args[0] == "--verify-assets")
{
    var folder = args[1]; var arch = args[3];
    var packagedManifest = ReleaseUpdate.Verify(File.ReadAllBytes(Path.Combine(folder, $"windows-{arch}.json")),
        File.ReadAllBytes(Path.Combine(folder, $"windows-{arch}.sig")), "owner/Ion", args[2], arch);
    var temporary = Path.Combine(Path.GetTempPath(), "ion-interop-" + Guid.NewGuid()); Directory.CreateDirectory(temporary);
    try
    {
        var archive = Path.Combine(folder, Path.GetFileName(new Uri(packagedManifest.Url).LocalPath));
        File.Copy(archive, Path.Combine(temporary, "update.zip"));
        ReleaseUpdate.VerifyArchive(temporary, packagedManifest);
        var extracted = Path.Combine(temporary, "extracted");
        UpdateArchive.Extract(archive, extracted); UpdateArchive.ValidateInstallation(extracted);
    }
    finally { Directory.Delete(temporary, true); }
    Console.WriteLine("PASS OpenSSL to .NET signature, ZIP and inventory interoperability"); return;
}
if (args.Length == 3 && args[0] == "--startup-fixture")
{
    if (args[2] == "exit") return;
    if (args[2] == "healthy") UpdateHandoff.SignalStartup(["--update-ready-file", args[1]]);
    Thread.Sleep(10000); return;
}

if (args.Length == 6 && args[0] == "--audit-helper")
{
    ReleaseArtifact.VerifyComponent(args[1], "Ion.Updater", args[2], args[3], args[4], args[5]);
    Console.WriteLine("PASS published updater architecture, version and embedded configuration"); return;
}
if (args.Length == 6 && args[0] == "--audit")
{
    ReleaseArtifact.VerifyDirectory(args[1], args[2], args[3], args[4], args[5]);
    Console.WriteLine("PASS published app/updater version, architecture, repository and public key");
    return;
}

int checks = 0;
void Check(bool condition) { checks++; if (!condition) throw new Exception("Check failed: " + checks); }
void Reject(Action action) { checks++; try { action(); } catch (Exception e) when (e is InvalidDataException or CryptographicException) { return; } throw new Exception("Expected rejection: " + checks); }
using var key = RSA.Create(3072);
var publicKey = Convert.ToBase64String(key.ExportSubjectPublicKeyInfo());
var manifest = new UpdateManifest("owner/Ion", "1.2.3.4", ReleaseUpdate.Architecture, $"https://github.com/owner/Ion/releases/download/v1.2.3/Ion-v1.2.3-windows-{ReleaseUpdate.Architecture}.zip", 3, Convert.ToHexString(SHA256.HashData(new byte[] { 1, 2, 3 })));
UpdateManifest Verify(UpdateManifest value, string? repository = null, string? architecture = null)
{
    var bytes = JsonSerializer.SerializeToUtf8Bytes(value);
    return ReleaseUpdate.Verify(bytes, key.SignData(bytes, HashAlgorithmName.SHA256, RSASignaturePadding.Pss), repository ?? "owner/Ion", publicKey, architecture ?? ReleaseUpdate.Architecture);
}
Check(Verify(manifest) == manifest);
Reject(() => Verify(manifest, "attacker/Ion"));
Reject(() => Verify(manifest, architecture: "other"));
Reject(() => Verify(manifest with { Url = "https://github.com.evil.test/owner/Ion/releases/download/v1/Ion.zip" }));
Reject(() => Verify(manifest with { Url = "https://github.com/other/Ion/releases/download/v1/Ion.zip" }));
Reject(() => Verify(manifest with { Size = -1 }));
Reject(() => Verify(manifest with { Sha256 = "bad" }));
Reject(() => Verify(manifest with { Version = "invalid" }));
var json = JsonSerializer.SerializeToUtf8Bytes(manifest);
var signature = key.SignData(json, HashAlgorithmName.SHA256, RSASignaturePadding.Pss);
json[0] ^= 1;
Reject(() => ReleaseUpdate.Verify(json, signature, "owner/Ion", publicKey, ReleaseUpdate.Architecture));
var root = Path.Combine(Path.GetTempPath(), "ion-update-tests-" + Guid.NewGuid());
Directory.CreateDirectory(root);
try
{
    var installation = Path.Combine(root, "installation"); Directory.CreateDirectory(installation);
    File.WriteAllText(Path.Combine(installation, "Ion.App.exe"), "app");
    File.WriteAllText(Path.Combine(installation, "ion-installation.json"), "{\"product\":\"io.mamahuhu.ion\",\"files\":[\"Ion.App.exe\"]}");
    UpdateArchive.ValidateInstallation(installation); checks++;
    Directory.CreateDirectory(Path.Combine(installation, "unrelated-directory"));
    Reject(() => UpdateArchive.ValidateInstallation(installation));
    Directory.Delete(Path.Combine(installation, "unrelated-directory"));
    if (!OperatingSystem.IsWindows()) // Creating Windows symlinks needs privileges/developer mode.
    {
        var rootLink = Path.Combine(root, "installation-link"); Directory.CreateSymbolicLink(rootLink, installation);
        Reject(() => UpdateArchive.ValidateInstallation(rootLink)); Directory.Delete(rootLink);
    }
    File.WriteAllText(Path.Combine(installation, "unrelated.txt"), "keep me");
    Reject(() => UpdateArchive.ValidateInstallation(installation));
    File.WriteAllBytes(Path.Combine(root, "update.zip"), [1, 2, 3]);
    ReleaseUpdate.VerifyArchive(root, manifest); checks++;
    File.WriteAllBytes(Path.Combine(root, "update.zip"), [3, 2, 1]);
    Reject(() => ReleaseUpdate.VerifyArchive(root, manifest));
    foreach (var name in new[] { "../escape", "/absolute", "C:/escape", "file:stream", "a/../../escape", "a./file", "a /file", "NUL.txt", "COM1/escape", "LPT².txt", "directory//file", "directory/./file", "a\u0001b" })
    {
        var zip = Path.Combine(root, "bad.zip");
        File.Delete(zip);
        using (var archive = ZipFile.Open(zip, ZipArchiveMode.Create)) archive.CreateEntry(name);
        Reject(() => UpdateArchive.Extract(zip, Path.Combine(root, "stage")));
    }
    var collision = Path.Combine(root, "collision.zip");
    using (var archive = ZipFile.Open(collision, ZipArchiveMode.Create)) { archive.CreateEntry("A"); archive.CreateEntry("a"); }
    Reject(() => UpdateArchive.Extract(collision, Path.Combine(root, "collision-stage")));
    var symlinkZip = Path.Combine(root, "symlink.zip");
    using (var archive = ZipFile.Open(symlinkZip, ZipArchiveMode.Create)) archive.CreateEntry("link").ExternalAttributes = unchecked((int)0xA0000000);
    Reject(() => UpdateArchive.Extract(symlinkZip, Path.Combine(root, "symlink-stage")));
    var existingStage = Path.Combine(root, "existing-stage"); Directory.CreateDirectory(existingStage);
    Reject(() => UpdateArchive.Extract(collision, existingStage));
    var target = Path.Combine(root, "app"); var staged = Path.Combine(root, "staged"); var backup = Path.Combine(root, "backup");
    Directory.CreateDirectory(target); Directory.CreateDirectory(staged);
    File.WriteAllText(Path.Combine(target, "Ion.App.exe"), "old"); File.WriteAllText(Path.Combine(staged, "Ion.App.exe"), "new");
    try { UpdateArchive.Swap(target, staged, backup, _ => throw new IOException("injected launch failure")); } catch (IOException) { }
    Check(File.ReadAllText(Path.Combine(target, "Ion.App.exe")) == "old");
    Directory.Move(staged + "-failed", staged);
    UpdateArchive.Swap(target, staged, backup, path => Check(File.ReadAllText(path) == "new"));
    Check(File.ReadAllText(Path.Combine(backup, "Ion.App.exe")) == "old");
    var recovered = Path.Combine(root, "recovered"); Directory.CreateDirectory(recovered);
    File.WriteAllText(Path.Combine(recovered, "Ion.App.exe"), "old");
    try { UpdateArchive.Swap(recovered, Path.Combine(root, "missing-stage"), Path.Combine(root, "recovery-backup"), _ => throw new Exception("Must not launch")); }
    catch (DirectoryNotFoundException) { checks++; }
    Check(File.ReadAllText(Path.Combine(recovered, "Ion.App.exe")) == "old");
    var failedStage = Path.Combine(root, "rollback-stage"); Directory.CreateDirectory(failedStage);
    File.WriteAllText(Path.Combine(failedStage, "Ion.App.exe"), "new");
    var failedBackup = Path.Combine(root, "rollback-backup");
    try
    {
        UpdateArchive.Swap(recovered, failedStage, failedBackup, _ =>
        { Directory.CreateDirectory(failedStage + "-failed"); throw new IOException("injected rollback obstruction"); });
        throw new Exception("Expected rollback failure");
    }
    catch (AggregateException error) { Check(error.InnerExceptions.Count == 2); }
    Check(File.ReadAllText(Path.Combine(failedBackup, "Ion.App.exe")) == "old");
    Check(File.ReadAllText(Path.Combine(recovered, "Ion.App.exe")) == "new");
}
finally { Directory.Delete(root, true); }
checks += await UpdateDownloadChecks.Run();
checks += await UpdateHandoffChecks.Run();
Console.WriteLine($"PASS {checks} update signature, archive and rollback checks");
