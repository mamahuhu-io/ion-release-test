using System.Text.Json;
namespace Ion.Platform;

// Only editable preferences live in a draft. Language and running workspace state
// are deliberately excluded and are read again when applying the draft.
public sealed class SettingsDraft
{
    public Appearance Appearance {get;set;}
    public TerminalPreferences Terminal {get;set;}
    public ShellProfile[] Profiles {get;set;}
    public string DefaultProfile {get;set;}
    public bool RestoreWorkspace {get;set;}
    public bool AutomaticallyCheckForUpdates {get;set;}
    public Dictionary<string,string> Shortcuts {get;set;}
    static readonly JsonSerializerOptions fingerprintJson=new(){NumberHandling=System.Text.Json.Serialization.JsonNumberHandling.AllowNamedFloatingPointLiterals};
    string baseline;
    public SettingsDraft(AppSettings current)
    {
        Appearance=current.Appearance;Terminal=current.Terminal;Profiles=current.Profiles.Select(p=>p with{Arguments=(string[])p.Arguments.Clone()}).ToArray();DefaultProfile=current.DefaultProfile;RestoreWorkspace=current.RestoreWorkspace;AutomaticallyCheckForUpdates=current.AutomaticallyCheckForUpdates;Shortcuts=new(current.Shortcuts);baseline=Fingerprint();
    }
    string Fingerprint()=>JsonSerializer.Serialize(new{Appearance,Terminal,Profiles,DefaultProfile,RestoreWorkspace,AutomaticallyCheckForUpdates,Shortcuts=Shortcuts.OrderBy(p=>p.Key).ToArray()},fingerprintJson);
    public bool IsDirty=>Fingerprint()!=baseline;
    public void Accept()=>baseline=Fingerprint();
    public AppSettings Merge(AppSettings live)=>live with{Appearance=Appearance,Terminal=Terminal,Profiles=Profiles.Select(p=>p with{Arguments=(string[])p.Arguments.Clone()}).ToArray(),DefaultProfile=DefaultProfile,RestoreWorkspace=RestoreWorkspace,AutomaticallyCheckForUpdates=AutomaticallyCheckForUpdates,Shortcuts=new(Shortcuts),Workspaces=RestoreWorkspace?live.Workspaces:[],ActiveTab=RestoreWorkspace?live.ActiveTab:0};
    public Dictionary<string,string> Validate(AppSettings live,IEnumerable<string> usedProfiles,bool checkPaths=true)
    {
        var errors=new Dictionary<string,string>();void Error(string key,string code)=>errors.TryAdd(key,code);
        if(!double.IsFinite(Appearance.FontSize)||Appearance.FontSize is <10 or >32)Error("fontSize","font_size");
        if(!FontNames.IsValid(Appearance.FontFamily))Error("font","font");
        if(Terminal.ScrollbackMiB>256)Error("scrollback","scrollback");
        if(Terminal.CommandNotificationSeconds is <1 or >3600)Error("notificationSeconds","notification_seconds");
        try{Terminal.Validate();}catch(InvalidDataException){Error("terminalPreferences","terminal_preferences");}
        if(Profiles.Length is <1 or >16)Error("profiles","profile_count");
        var ids=new HashSet<string>(StringComparer.Ordinal);
        foreach(var p in Profiles)
        {
            string key="profile."+p.Id;
            if(string.IsNullOrWhiteSpace(p.Id)||p.Id.Length>64||!ids.Add(p.Id))Error("profiles","profile_id");
            if(string.IsNullOrWhiteSpace(p.Name)||p.Name.Length>64||p.Name.Any(char.IsControl))Error(key+".name","name");
            if(string.IsNullOrWhiteSpace(p.Executable)||!Path.IsPathFullyQualified(p.Executable)||p.Executable.Contains('\0')||checkPaths&&!File.Exists(p.Executable))Error(key+".executable","executable");
            if(string.IsNullOrWhiteSpace(p.Directory)||!Path.IsPathFullyQualified(p.Directory)||p.Directory.Contains('\0')||checkPaths&&!Directory.Exists(p.Directory))Error(key+".directory","directory");
            if(p.Arguments==null||p.Arguments.Length>128||p.Arguments.Any(a=>a==null||a.Length>4000||a.Contains('\0')))Error(key+".arguments","arguments");
            else if(System.Text.Encoding.UTF8.GetByteCount(JsonSerializer.Serialize(p))>=24000)Error(key+".arguments","payload");
        }
        if(!ids.Contains(DefaultProfile))Error("defaultProfile","default_profile");
        if(usedProfiles.Any(id=>!ids.Contains(id)))Error("profiles","profile_in_use");
        var chords=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        foreach(var (id,_) in new AppSettings().Shortcuts)
        {
            if(!Shortcuts.TryGetValue(id,out var value)){Error("shortcut."+id,"shortcut");continue;}
            try{string chord=KeyChord.Parse(value).Canonical;if(chords.TryGetValue(chord,out string? other)){Error("shortcut."+id,"shortcut_duplicate");Error("shortcut."+other,"shortcut_duplicate");}else chords[chord]=id;}catch(InvalidDataException){Error("shortcut."+id,"shortcut");}
        }
        if(Shortcuts.Count!=7)Error("shortcuts","shortcut");
        if(errors.Count==0)try{Merge(live).Validate(checkPaths);}catch(InvalidDataException){Error("configuration","configuration");}
        return errors;
    }
}

public sealed class SettingsChangedException():IOException("Settings changed outside this draft. Reload before saving.");
public sealed class SettingsEditReview
{
    internal SettingsStore Owner {get;}
    internal System.Text.Json.Nodes.JsonObject Projection {get;}
    internal SettingsEditReview(SettingsStore owner,System.Text.Json.Nodes.JsonObject projection){Owner=owner;Projection=projection;}
}
