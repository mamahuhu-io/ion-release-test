using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text.Json;

namespace Ion.Platform;

// An explicit, aggregate-only report: never read settings, vaults, trust files,
// transfer journals, environment variables or terminal contents.
public static class Diagnostics
{
    public static string Snapshot(int tabs, int panes, bool readOnly)
    {
        using var process = Process.GetCurrentProcess();
        return JsonSerializer.Serialize(new
        {
            schema = 1, utc = DateTimeOffset.UtcNow,
            version = typeof(Diagnostics).Assembly.GetName().Version?.ToString(),
            os = Environment.OSVersion.VersionString,
            osArchitecture = RuntimeInformation.OSArchitecture.ToString(),
            processArchitecture = RuntimeInformation.ProcessArchitecture.ToString(),
            framework = RuntimeInformation.FrameworkDescription,
            tabs, panes, settingsReadOnly = readOnly,
            workingSetBytes = process.WorkingSet64, privateBytes = process.PrivateMemorySize64,
            handles = process.HandleCount, threads = process.Threads.Count,
            scope = "Development build; no native x64 device acceptance or release signing implied."
        }, new JsonSerializerOptions { WriteIndented = true });
    }
}
