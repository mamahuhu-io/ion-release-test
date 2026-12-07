using System.Diagnostics;

namespace Ion.Updates;

public static class UpdateHandoff
{
    public static void SignalStartup(string[] arguments)
    {
        var index = Array.IndexOf(arguments, "--update-ready-file");
        if (index < 0) return;
        if (index + 1 >= arguments.Length) throw new InvalidDataException("Missing update startup acknowledgement.");
        var path = Path.GetFullPath(arguments[index + 1]);
        if (!string.Equals(Path.GetDirectoryName(path), Path.TrimEndingDirectorySeparator(Path.GetFullPath(Path.GetTempPath())), StringComparison.OrdinalIgnoreCase) ||
            !System.Text.RegularExpressions.Regex.IsMatch(Path.GetFileName(path), @"\AIon-restarted-[a-f0-9]{32}\.ready\z"))
            throw new InvalidDataException("Invalid update startup acknowledgement path.");
        using var file = new FileStream(path, FileMode.CreateNew, FileAccess.Write, FileShare.Read);
        file.WriteByte(1);
    }

    public static void WaitForStartup(Process process, string acknowledgement, TimeSpan? timeout = null)
    {
        var watch = Stopwatch.StartNew();
        try
        {
            while (!File.Exists(acknowledgement))
            {
                if (process.HasExited) throw new IOException("Updated Ion exited before completing startup.");
                if (watch.Elapsed > (timeout ?? TimeSpan.FromMinutes(1))) throw new TimeoutException("Updated Ion did not confirm startup.");
                Thread.Sleep(50);
            }
            if (process.WaitForExit(1000)) throw new IOException("Updated Ion exited immediately after startup.");
        }
        catch
        {
            if (!process.HasExited) { process.Kill(entireProcessTree: true); process.WaitForExit(5000); }
            throw;
        }
        finally { try { File.Delete(acknowledgement); } catch (IOException) { } catch (UnauthorizedAccessException) { } }
    }

    public static void EnsureSeparateData(string installation, string data)
    {
        installation = Path.TrimEndingDirectorySeparator(Path.GetFullPath(installation));
        data = Path.TrimEndingDirectorySeparator(Path.GetFullPath(data));
        if (data.Equals(installation, StringComparison.OrdinalIgnoreCase) ||
            data.StartsWith(installation + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase) ||
            installation.StartsWith(data + Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase))
            throw new InvalidDataException("Install Ion and keep its user data in separate directories.");
    }

    public static async Task WaitForReady(Process helper, string directory, CancellationToken cancellation)
    {
        using var deadline = CancellationTokenSource.CreateLinkedTokenSource(cancellation);
        deadline.CancelAfter(TimeSpan.FromMinutes(5));
        try
        {
            while (!File.Exists(Path.Combine(directory, "ready")))
            {
                if (helper.HasExited) throw new IOException("Update preparation failed. See " + Path.Combine(directory, "result.txt"));
                await Task.Delay(100, deadline.Token);
            }
        }
        catch
        {
            // The helper needs explicit authorization as well as parent exit before replacing anything.
            File.WriteAllText(Path.Combine(directory, "cancel"), "cancel");
            throw;
        }
    }
}
