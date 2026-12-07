using System.Text.Json;
namespace Ion.Platform;

public sealed record TerminalPreferences
{
    // Bytes, matching Ghostty's bounded history budget (not lines).
    public uint ScrollbackMiB {get;init;}=10;
    public bool HidePointerWhileTyping {get;init;}=false;
    public bool CopyOnSelect {get;init;}=false;
    public bool PasteProtection {get;init;}=true;
    public string ClipboardRead {get;init;}="deny";
    public string ClipboardWrite {get;init;}="deny";
    public bool InheritTabDirectory {get;init;}=true;
    public bool InheritSplitDirectory {get;init;}=true;
    public string ConfirmClose {get;init;}="always";
    public bool CommandTitles {get;init;}=true;
    public bool CommandNotifications {get;init;}=false;
    public uint CommandNotificationSeconds {get;init;}=10;
    public string CommandNotificationAction {get;init;}="attention";
    public string Bell {get;init;}="off";
    public void Validate()
    {
        if(ScrollbackMiB>256 || ClipboardRead is not ("deny" or "ask" or "allow") || ClipboardWrite is not ("deny" or "ask" or "allow") || ConfirmClose is not ("always" or "command" or "never") || CommandNotificationSeconds is <1 or >3600 || CommandNotificationAction is not ("attention" or "sound" or "both") || Bell is not ("off" or "attention" or "sound" or "both"))throw new InvalidDataException("Invalid terminal preferences.");
    }
    public static bool NeedsPasteConfirmation(string text)=>text.Contains('\n')||text.Contains('\r')||text.Any(c=>char.IsControl(c)&&c!='\t');
    public static string? LocalDirectory(string report,bool remote)
    {
        if(remote||string.IsNullOrWhiteSpace(report))return null;
        string path;
        if(Path.IsPathFullyQualified(report)&&!report.StartsWith("\\\\",StringComparison.Ordinal))path=report;
        else
        {
            if(!Uri.TryCreate(report,UriKind.Absolute,out var uri)||!uri.IsFile||!string.IsNullOrEmpty(uri.UserInfo)||!string.IsNullOrEmpty(uri.Query)||!string.IsNullOrEmpty(uri.Fragment))return null;
            if(uri.Host.Length>0&&!uri.Host.Equals("localhost",StringComparison.OrdinalIgnoreCase)&&!uri.Host.Equals(Environment.MachineName,StringComparison.OrdinalIgnoreCase))return null;
            path=Uri.UnescapeDataString(uri.AbsolutePath);
            if(OperatingSystem.IsWindows()&&path.Length>3&&path[0]=='/'&&char.IsAsciiLetter(path[1])&&path[2]==':')path=path[1..].Replace('/','\\');
        }
        if(OperatingSystem.IsWindows()&&(path.Length<3||!char.IsAsciiLetter(path[0])||path[1]!=':'))return null;
        return Path.IsPathFullyQualified(path)&&!path.StartsWith("\\\\",StringComparison.Ordinal)&&Directory.Exists(path)?path:null;
    }
    public bool NeedsClose(bool running,bool command,bool files)=>files||running&&(ConfirmClose=="always"||ConfirmClose=="command"&&command);
}
public static class FontNames
{
    public static bool IsValid(string? name)=>!string.IsNullOrWhiteSpace(name)&&name.Length<=64&&!name.Any(char.IsControl);
}
public static class SettingsExport
{
    // Profiles may contain passwords/tokens in arguments. Diagnostic export
    // deliberately excludes profiles, workspace labels and all vault data.
    public static string Create(AppSettings value)=>JsonSerializer.Serialize(new{format="ion-effective-preferences",version=1,platform="windows",applicationVersion=typeof(SettingsExport).Assembly.GetName().Version?.ToString(),value.Appearance,value.Terminal,value.RestoreWorkspace,value.Language,value.Shortcuts,omitted=new[]{"shell profiles and arguments","workspace state","vaults and credentials"}},new JsonSerializerOptions{WriteIndented=true});
}
