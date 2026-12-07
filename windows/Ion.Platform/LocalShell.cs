namespace Ion.Platform;

public static class LocalShell
{
    public static string Executable(bool powershell) => powershell ? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "WindowsPowerShell", "v1.0", "powershell.exe") : Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.System), "cmd.exe");
    public static string[] Arguments(bool powershell) => powershell ? ["-NoLogo", "-NoProfile"] : ["/D", "/Q"];
}
