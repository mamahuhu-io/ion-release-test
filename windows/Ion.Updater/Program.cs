using System.Diagnostics;
using System.Security.Cryptography;
using System.Text;
using Ion.Updates;

// Prepare while Ion is alive. A ready/proceed handshake prevents a failed helper
// or an unexpected parent crash from authorizing installation.
if (args.Length != 5 || !OperatingSystem.IsWindows()) return 2;
var source = Path.GetFullPath(args[0]);
var target = Path.TrimEndingDirectorySeparator(Path.GetFullPath(args[1]));
var data = Path.GetFullPath(args[3]);
var parent = Path.GetDirectoryName(target) ?? throw new InvalidDataException("Invalid installation path.");
var staged = Path.Combine(parent, ".Ion-stage-" + Guid.NewGuid().ToString("N"));
var backup = Path.Combine(parent, ".Ion-backup-" + Guid.NewGuid().ToString("N"));
using var installerGuard = new Mutex(false, "Local\\Ion.Updater." + ReleaseUpdate.Architecture);
bool swapAttempted = false;
try
{
    UpdateHandoff.EnsureSeparateData(target, data);
    if (!ReleaseUpdate.Configured || !File.Exists(Path.Combine(target, "Ion.App.exe")))
        throw new InvalidDataException("Not an Ion installation.");
    var lockName = Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(target.ToUpperInvariant())))[..16];
    using var installationLock = new FileStream(Path.Combine(parent, ".Ion-update-" + lockName + ".lock"),
        FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    using var process = Process.GetProcessById(int.Parse(args[2]));
    if (process.StartTime.ToUniversalTime().Ticks != long.Parse(args[4]) ||
        !string.Equals(Path.GetDirectoryName(process.MainModule!.FileName), target, StringComparison.OrdinalIgnoreCase))
        throw new InvalidDataException("Process is not the target installation.");
    var manifest = ReleaseUpdate.Verify(File.ReadAllBytes(Path.Combine(source, "manifest.json")),
        File.ReadAllBytes(Path.Combine(source, "manifest.sig")), ReleaseUpdate.Repository, ReleaseUpdate.PublicKey, ReleaseUpdate.Architecture);
    ReleaseUpdate.VerifyArchive(source, manifest);
    UpdateArchive.ValidateInstallation(target);
    var current = ReleaseArtifact.ReadIdentity(Path.Combine(target, "Ion.App.dll")).Version;
    if (Version.Parse(manifest.Version) <= current)
        throw new InvalidDataException("Update is not newer than the installed application.");
    UpdateArchive.Extract(Path.Combine(source, "update.zip"), staged);
    UpdateArchive.ValidateInstallation(staged);
    ReleaseArtifact.VerifyDirectory(staged, ReleaseUpdate.Repository, ReleaseUpdate.PublicKey, manifest.Version, ReleaseUpdate.Architecture);
    File.WriteAllText(Path.Combine(source, "ready"), "ready");
    var watch = Stopwatch.StartNew();
    while (!File.Exists(Path.Combine(source, "proceed")))
    {
        if (process.HasExited || File.Exists(Path.Combine(source, "cancel")) || watch.Elapsed > TimeSpan.FromMinutes(5))
            throw new OperationCanceledException("Ion did not authorize installation.");
        Thread.Sleep(100);
    }
    if (!process.WaitForExit(120000)) throw new TimeoutException("Ion did not exit. Installation cancelled.");
    // Do not change the installation if another instance acquired the same profile after parent exit.
    using (var profileLock = new FileStream(Path.Combine(data, "instance.lock"), FileMode.Open, FileAccess.ReadWrite, FileShare.None))
    {
        UpdateArchive.ValidateInstallation(target);
        swapAttempted = true;
        UpdateArchive.Swap(target, staged, backup, path =>
        {
            // Release the data lock before the restarted app tries to acquire it.
            profileLock.Dispose();
            var start = new ProcessStartInfo(path) { UseShellExecute = false, WorkingDirectory = target };
            start.ArgumentList.Add("--data-dir"); start.ArgumentList.Add(data);
            var acknowledgement = Path.Combine(Path.GetTempPath(), "Ion-restarted-" + Guid.NewGuid().ToString("N") + ".ready");
            start.ArgumentList.Add("--update-ready-file"); start.ArgumentList.Add(acknowledgement);
            using var restarted = Process.Start(start) ?? throw new IOException("Could not restart Ion.");
            UpdateHandoff.WaitForStartup(restarted, acknowledgement);
        });
    }
    string registrationWarning = "";
    try { UserInstallation.UpdateVersion(target, manifest.Version, ReleaseUpdate.Architecture); }
    catch (Exception error) when (error is IOException or UnauthorizedAccessException or System.Security.SecurityException)
    { registrationWarning = "\nThe application was updated, but Windows version registration could not be refreshed: " + error.Message; }
    TryReport("Updated successfully. Previous installation: " + backup + registrationWarning);
    return 0;
}
catch (Exception error)
{
    var details = error + "\nInstallation: " + target + "\nBackup: " + backup + "\nStaging: " + staged;
    TryReport(details);
    Native.MessageBox(IntPtr.Zero, error.Message + "\n\n" + Path.Combine(source, "result.txt"), "Ion update failed", 0x10);
    return 1;
}
finally
{
    // Keep recovery files if a swap/rollback failed; never delete the only remaining new/old copy.
    if (!swapAttempted)
    {
        try { if (Directory.Exists(staged)) Directory.Delete(staged, true); }
        catch (IOException) { } catch (UnauthorizedAccessException) { }
    }
}

void TryReport(string text)
{
    try { File.WriteAllText(Path.Combine(source, "result.txt"), text); }
    catch (IOException) { } catch (UnauthorizedAccessException) { }
}

internal static class Native
{
    [System.Runtime.InteropServices.DllImport("user32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    internal static extern int MessageBox(IntPtr window, string text, string caption, uint type);
}
