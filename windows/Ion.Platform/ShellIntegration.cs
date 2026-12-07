using System.Text;
namespace Ion.Platform;

public static class ShellIntegration
{
    public static bool CanBridge(ShellProfile profile)=>new[]{"powershell.exe","pwsh.exe"}.Contains(Path.GetFileName(profile.Executable),StringComparer.OrdinalIgnoreCase) && profile.Arguments.All(a=>new[]{"-NoLogo","-NoProfile","-NoExit"}.Contains(a,StringComparer.OrdinalIgnoreCase));
    public static IReadOnlyDictionary<string,string> BridgeEnvironment(ShellProfile profile,SSHBridge.SSHBridgeEndpoint endpoint,string helper)
    {
        if(!CanBridge(profile))throw new ArgumentException("Interactive PowerShell profile required.");
        if(!Path.IsPathFullyQualified(helper)||!File.Exists(helper))throw new FileNotFoundException("Installed SSH helper required.");
        var environment=new Dictionary<string,string>(endpoint.EnvironmentVariables()){{"ION_SSH_BRIDGE_HELPER",helper}};
        return environment;
    }
    // PROMPT is supplied only to the child environment. No registry, batch file or
    // /K command is introduced; $P expansion is data, not command evaluation.
    public static IReadOnlyDictionary<string,string>? EnvironmentOverrides(ShellProfile profile)
    {
        if(SessionIdentity.Kind(profile.Executable)!=SessionKind.CommandPrompt || profile.Arguments.Any(a=>!new[]{"/D","/Q"}.Contains(a,StringComparer.OrdinalIgnoreCase)))return null;
        string prompt=Environment.GetEnvironmentVariable("PROMPT")??"$P$G";
        if(prompt.Length>4000)return null;
        const string marker="$e]9;9;$P$e\\";
        return new Dictionary<string,string>{{"PROMPT",prompt.Contains(marker,StringComparison.Ordinal)?prompt:marker+prompt}};
    }
    public static string[] Arguments(ShellProfile profile)
    {
        string exe=Path.GetFileName(profile.Executable);
        if (!exe.Equals("powershell.exe",StringComparison.OrdinalIgnoreCase) && !exe.Equals("pwsh.exe",StringComparison.OrdinalIgnoreCase))return profile.Arguments;
        // Never reinterpret -Command/-File/custom launch modes. These can still use OSC titles.
        if(profile.Arguments.Any(a=>!new[]{"-NoLogo","-NoProfile","-NoExit"}.Contains(a,StringComparer.OrdinalIgnoreCase)))return profile.Arguments;
        using var stream=typeof(ShellIntegration).Assembly.GetManifestResourceStream("Ion.Platform.Resources.shell-integration.ps1")!;
        using var reader=new StreamReader(stream);
        return [..profile.Arguments.Where(a=>!a.Equals("-NoExit",StringComparison.OrdinalIgnoreCase)),"-NoExit","-EncodedCommand",Convert.ToBase64String(Encoding.Unicode.GetBytes(reader.ReadToEnd()))];
    }
}
