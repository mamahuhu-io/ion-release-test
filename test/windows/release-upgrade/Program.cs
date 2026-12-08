using System.Diagnostics;
using System.Globalization;
using System.Runtime.Versioning;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;
using Ion.Updates;
using Microsoft.Win32;

if (args.Length != 4 || !OperatingSystem.IsWindows())
    throw new ArgumentException("Run on Windows: OLD_VERSION NEW_VERSION ARCH NEW_TEST_DIRECTORY");
await NativeReleaseUpgrade.Run(args[0], args[1], args[2], args[3]);

[SupportedOSPlatform("windows")]
static class NativeReleaseUpgrade
{
    static readonly HttpClient Http = new() { Timeout = TimeSpan.FromMinutes(15) };
    static readonly JsonSerializerOptions Json = new() { WriteIndented = true, PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
    static string Repository => Environment.GetEnvironmentVariable("RELEASE_REPOSITORY") ?? throw new Exception("Missing RELEASE_REPOSITORY");
    static string PublicKey => Environment.GetEnvironmentVariable("UPDATE_PUBLIC_KEY") ?? throw new Exception("Missing UPDATE_PUBLIC_KEY");

    public static async Task Run(string oldVersion, string newVersion, string architecture, string root)
    {
        if (!Regex.IsMatch(oldVersion, @"\A[0-9]+\.[0-9]+\.[0-9]+\z") ||
            !Regex.IsMatch(newVersion, @"\A[0-9]+\.[0-9]+\.[0-9]+\z") ||
            Version.Parse(oldVersion) >= Version.Parse(newVersion) ||
            architecture != ReleaseUpdate.Architecture || !ReleaseUpdate.ValidRepository(Repository) || PublicKey.Length == 0)
            throw new ArgumentException("Invalid native upgrade acceptance identity");
        root = Path.GetFullPath(root);
        if (Directory.Exists(root)) throw new IOException("Acceptance requires a new test directory");
        Directory.CreateDirectory(root);
        var checks = new List<object>();
        try
        {
            var previous = await Download(root, oldVersion, architecture, "previous");
            var latest = await Download(root, newVersion, architecture, "latest");
            if (Version.Parse(latest.Manifest.Version) <= Version.Parse(previous.Manifest.Version)) throw new Exception("Update does not increase version");
            checks.Add(await Upgrade(root, previous, latest, architecture, installed: false));
            checks.Add(await Upgrade(root, previous, latest, architecture, installed: true));
            File.WriteAllText(Path.Combine(root, "report.json"), JsonSerializer.Serialize(new
            {
                passed = true, repository = Repository, architecture,
                oldVersion = previous.Manifest.Version, newVersion = latest.Manifest.Version,
                checks, boundary = "Native application startup, helper handoff, replacement, restart, profile sentinel and registration; interactive download-window UX is separate."
            }, Json));
            Console.WriteLine("PASS native released ZIP upgrade and installed-layout upgrade: " + architecture);
        }
        catch (Exception error)
        {
            File.WriteAllText(Path.Combine(root, "report.json"), JsonSerializer.Serialize(new { passed = false, architecture, oldVersion, newVersion, checks, error = error.ToString() }, Json));
            throw;
        }
    }

    sealed record Package(string Directory, string Extracted, UpdateManifest Manifest);

    static async Task<Package> Download(string root, string version, string architecture, string label)
    {
        var directory = Path.Combine(root, "packages", label);
        Directory.CreateDirectory(directory);
        var prefix = $"https://github.com/{Repository}/releases/download/v{version}/";
        var json = await Http.GetByteArrayAsync(prefix + $"windows-{architecture}.json");
        var signature = await Http.GetByteArrayAsync(prefix + $"windows-{architecture}.sig");
        if (json.Length > 65536 || signature.Length > 4096) throw new InvalidDataException("Oversized release metadata");
        var manifest = ReleaseUpdate.Verify(json, signature, Repository, PublicKey, architecture);
        if (Version.Parse(manifest.Version).ToString(3) != version) throw new InvalidDataException("Unexpected release version");
        await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.json"), json);
        await File.WriteAllBytesAsync(Path.Combine(directory, "manifest.sig"), signature);
        using var deadline = new CancellationTokenSource(TimeSpan.FromMinutes(15));
        using var response = await Http.GetAsync(manifest.Url, HttpCompletionOption.ResponseHeadersRead, deadline.Token);
        response.EnsureSuccessStatusCode();
        await using (var input = await response.Content.ReadAsStreamAsync(deadline.Token))
        await using (var output = new FileStream(Path.Combine(directory, "update.zip"), FileMode.CreateNew))
        {
            var buffer = new byte[131072]; long total = 0; int count;
            while ((count = await input.ReadAsync(buffer, deadline.Token)) > 0)
            {
                total += count;
                if (total > manifest.Size) throw new InvalidDataException("Release download exceeds signed length");
                await output.WriteAsync(buffer.AsMemory(0, count), deadline.Token);
            }
            if (total != manifest.Size) throw new InvalidDataException("Truncated release download");
        }
        ReleaseUpdate.VerifyArchive(directory, manifest);
        var extracted = Path.Combine(directory, "extracted");
        UpdateArchive.Extract(Path.Combine(directory, "update.zip"), extracted);
        UpdateArchive.ValidateInstallation(extracted);
        ReleaseArtifact.VerifyDirectory(extracted, Repository, PublicKey, manifest.Version, architecture);
        return new(directory, extracted, manifest);
    }

    static void Copy(string source, string destination)
    {
        Directory.CreateDirectory(destination);
        foreach (var file in Directory.EnumerateFiles(source, "*", SearchOption.AllDirectories))
        {
            var target = Path.Combine(destination, Path.GetRelativePath(source, file));
            Directory.CreateDirectory(Path.GetDirectoryName(target)!);
            File.Copy(file, target);
        }
    }

    static async Task<object> Upgrade(string root, Package previous, Package latest, string architecture, bool installed)
    {
        var test = Path.Combine(root, installed ? "installed-layout" : "portable");
        var installation = Path.Combine(test, "installation");
        var target = Path.Combine(installation, "app");
        var data = Path.Combine(test, "profile");
        var attempt = Path.Combine(test, "handoff");
        Copy(previous.Extracted, target);
        Directory.CreateDirectory(data); Directory.CreateDirectory(attempt);
        await File.WriteAllTextAsync(Path.Combine(data, "settings.json"), """
            {"Version":2,"Language":"en-US","AutomaticallyCheckForUpdates":false,"RestoreWorkspace":false,"Terminal":{"ConfirmClose":"never"}}
            """);
        var sentinel = RandomNumberGenerator.GetBytes(4096);
        await File.WriteAllBytesAsync(Path.Combine(data, "release-acceptance-sentinel.bin"), sentinel);
        foreach (var name in new[] { "manifest.json", "manifest.sig", "update.zip" })
            File.Copy(Path.Combine(latest.Directory, name), Path.Combine(attempt, name));
        Copy(Path.Combine(installed ? latest.Extracted : previous.Extracted, "updater"), Path.Combine(attempt, "helper"));
        var uninstallSentinel = Path.Combine(installation, "uninstall-owner-sentinel.bin");
        using var hive = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, RegistryView.Registry64);
        bool ownsRegistration = false;
        Process? parent = null, helper = null;
        try
        {
            if (installed)
            {
                using var existing = hive.OpenSubKey(UserInstallation.RegistrationKey(architecture));
                if (existing != null) throw new Exception("A pre-existing Ion registration must not be modified by acceptance");
                using var entry = hive.CreateSubKey(UserInstallation.RegistrationKey(architecture));
                entry.SetValue("InstallLocation", installation); entry.SetValue("DisplayVersion", previous.Manifest.Version);
                ownsRegistration = true;
                File.WriteAllText(Path.Combine(installation, "ion-user-installation.ini"), $"[Installation]\r\nProduct=io.mamahuhu.ion\r\nArchitecture={architecture}\r\n");
                File.WriteAllBytes(uninstallSentinel, sentinel);
            }
            var acknowledgement = Path.Combine(Path.GetTempPath(), "Ion-restarted-" + Guid.NewGuid().ToString("N") + ".ready");
            var start = new ProcessStartInfo(Path.Combine(target, "Ion.App.exe")) { UseShellExecute = false, WorkingDirectory = target };
            foreach (var arg in new[] { "--data-dir", data, "--update-ready-file", acknowledgement }) start.ArgumentList.Add(arg);
            parent = Process.Start(start) ?? throw new Exception("Could not start the previous released app");
            UpdateHandoff.WaitForStartup(parent, acknowledgement);
            var update = new ProcessStartInfo(Path.Combine(attempt, "helper", "Ion.Updater.exe")) { UseShellExecute = false };
            foreach (var arg in new[] { attempt, target, parent.Id.ToString(CultureInfo.InvariantCulture), data,
                parent.StartTime.ToUniversalTime().Ticks.ToString(CultureInfo.InvariantCulture) }) update.ArgumentList.Add(arg);
            helper = Process.Start(update) ?? throw new Exception("Could not start detached updater");
            await UpdateHandoff.WaitForReady(helper, attempt, CancellationToken.None);
            File.WriteAllText(Path.Combine(attempt, "proceed"), "install");
            if (!parent.CloseMainWindow()) throw new Exception("Previous app has no closable native window");
            await parent.WaitForExitAsync().WaitAsync(TimeSpan.FromMinutes(2));
            await helper.WaitForExitAsync().WaitAsync(TimeSpan.FromMinutes(3));
            if (helper.ExitCode != 0) throw new Exception("Updater failed: " + File.ReadAllText(Path.Combine(attempt, "result.txt")));
            var result = File.ReadAllText(Path.Combine(attempt, "result.txt"));
            if (!result.StartsWith("Updated successfully.") || result.Contains("could not be refreshed")) throw new Exception("Unexpected update result: " + result);
            UpdateArchive.ValidateInstallation(target);
            ReleaseArtifact.VerifyDirectory(target, Repository, PublicKey, latest.Manifest.Version, architecture);
            var backups = Directory.GetDirectories(installation, ".Ion-backup-*");
            if (backups.Length != 1) throw new Exception("Missing recovery backup");
            UpdateArchive.ValidateInstallation(backups[0]);
            ReleaseArtifact.VerifyDirectory(backups[0], Repository, PublicKey, previous.Manifest.Version, architecture);
            if (!File.ReadAllBytes(Path.Combine(data, "release-acceptance-sentinel.bin")).SequenceEqual(sentinel)) throw new Exception("Profile data changed");
            using var settings = JsonDocument.Parse(File.ReadAllBytes(Path.Combine(data, "settings.json")));
            if (settings.RootElement.GetProperty("Language").GetString() != "en-US") throw new Exception("Profile settings were not retained");
            if (installed)
            {
                using var entry = hive.OpenSubKey(UserInstallation.RegistrationKey(architecture));
                if (entry?.GetValue("DisplayVersion") as string != latest.Manifest.Version || !File.ReadAllBytes(uninstallSentinel).SequenceEqual(sentinel))
                    throw new Exception("Installer registration or installer-owned files were not preserved/refreshed");
            }
            return new { kind = installed ? "new-helper-installed-layout" : "released-old-helper-portable", passed = true,
                previousStartup = true, helperReady = true, replacement = true, restartAcknowledged = true,
                profileRetained = true, recoveryBackup = true, installerFilesAndVersion = installed };
        }
        finally
        {
            if (helper != null && !helper.HasExited) { File.WriteAllText(Path.Combine(attempt, "cancel"), "cancel"); helper.Kill(entireProcessTree: true); helper.WaitForExit(10000); }
            foreach (var process in Process.GetProcessesByName("Ion.App"))
            {
                using (process)
                {
                    try
                    {
                        if (!string.Equals(process.MainModule?.FileName, Path.Combine(target, "Ion.App.exe"), StringComparison.OrdinalIgnoreCase)) continue;
                        process.CloseMainWindow();
                        if (!process.WaitForExit(20000)) { process.Kill(entireProcessTree: true); process.WaitForExit(10000); }
                    }
                    catch (InvalidOperationException) { }
                }
            }
            parent?.Dispose(); helper?.Dispose();
            if (ownsRegistration)
            {
                using var entry = hive.OpenSubKey(UserInstallation.RegistrationKey(architecture));
                if (entry?.GetValue("InstallLocation") as string == installation) hive.DeleteSubKeyTree(UserInstallation.RegistrationKey(architecture));
            }
        }
    }
}
