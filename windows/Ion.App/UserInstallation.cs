using Microsoft.Win32;

namespace Ion.Updates;

public static class UserInstallation
{
    public static string RegistrationKey(string architecture) => architecture is "x64" or "arm64"
        ? @"Software\Microsoft\Windows\CurrentVersion\Uninstall\io.mamahuhu.ion." + architecture + "_is1"
        : throw new InvalidDataException("Invalid installation architecture.");

    // Portable installs have no registration. Never modify another installation's
    // entry, elevate, or put installer-owned files in the replaceable payload.
    [System.Runtime.Versioning.SupportedOSPlatform("windows")]
    public static void UpdateVersion(string payload, string version, string architecture)
    {
        if (!string.Equals(Path.GetFileName(payload), "app", StringComparison.OrdinalIgnoreCase)) return;
        var root = Path.GetDirectoryName(payload)!;
        var marker = Path.Combine(root, "ion-user-installation.ini");
        if (!File.Exists(marker)) return;
        if ((File.GetAttributes(root) & FileAttributes.ReparsePoint) != 0 ||
            (File.GetAttributes(marker) & FileAttributes.ReparsePoint) != 0 || new FileInfo(marker).Length > 4096) return;
        var lines = File.ReadAllLines(marker);
        if (!lines.Contains("Product=io.mamahuhu.ion") || !lines.Contains("Architecture=" + architecture)) return;
        using var hive = RegistryKey.OpenBaseKey(RegistryHive.CurrentUser, RegistryView.Registry64);
        using var key = hive.OpenSubKey(RegistrationKey(architecture), writable: true);
        if (key?.GetValue("InstallLocation") is not string location ||
            !string.Equals(Path.TrimEndingDirectorySeparator(Path.GetFullPath(location)), root, StringComparison.OrdinalIgnoreCase)) return;
        var parsed = Version.Parse(version);
        key.SetValue("DisplayVersion", version);
        key.SetValue("MajorVersion", parsed.Major, RegistryValueKind.DWord);
        key.SetValue("MinorVersion", parsed.Minor, RegistryValueKind.DWord);
        key.SetValue("VersionMajor", parsed.Major, RegistryValueKind.DWord);
        key.SetValue("VersionMinor", parsed.Minor, RegistryValueKind.DWord);
    }
}
