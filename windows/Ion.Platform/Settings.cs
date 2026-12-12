using System.Text.Json;

namespace Ion.Platform;

public sealed record ShellProfile
{
    public string Id { get; init; } = Guid.NewGuid().ToString("N");
    public string Name { get; init; } = "PowerShell";
    public string Executable { get; init; } = LocalShell.Executable(true);
    public string[] Arguments { get; init; } = LocalShell.Arguments(true);
    public string Directory { get; init; } = Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
}

public sealed record Appearance
{
    public string Theme { get; init; } = "terminal";
    public string TerminalThemeId { get; init; } = "";
    public bool? LegacyTerminalLight {get;init;}
    public string FontFamily { get; init; } = "Consolas";
    public double FontSize { get; init; } = 16;
    public string CursorStyle {get;init;}="block";
    public string CursorBlink {get;init;}="terminal";
    [System.Text.Json.Serialization.JsonIgnore] public double CellWidth => FontSize * .625;
    [System.Text.Json.Serialization.JsonIgnore] public double CellHeight => Math.Ceiling(FontSize * 1.375);
    [System.Text.Json.Serialization.JsonIgnore] public TerminalTheme Colors=>TerminalThemes.Resolve(TerminalThemeId,LegacyTerminalLight??Theme=="light");
    [System.Text.Json.Serialization.JsonIgnore] public uint Foreground=>Colors.Foreground;
    [System.Text.Json.Serialization.JsonIgnore] public uint Background=>Colors.Background;
}

public sealed record WorkspaceState
{
    public string Title { get; init; } = "Terminal";
    public bool? AutomaticTitle { get; init; }
    public string[] Profiles { get; init; } = ["powershell"];
    public string Direction { get; init; } = "columns";
    public int ActivePane { get; init; }

    public WorkspaceState? LocalOnly(IReadOnlyList<bool> remote)
    {
        if (remote.Count != Profiles.Length) throw new ArgumentException("Pane identities do not match the workspace.", nameof(remote));
        var indices = Enumerable.Range(0, Profiles.Length).Where(i => !remote[i]).ToArray();
        if (indices.Length == 0) return null;
        if (indices.Length == Profiles.Length) return this;
        int active = Array.IndexOf(indices, ActivePane);
        if (active < 0) active = Math.Max(0, indices.Count(i => i < ActivePane) - 1);
        return this with { Profiles = indices.Select(i => Profiles[i]).ToArray(), ActivePane = active };
    }
}

public sealed record AppSettings
{
    public int Version { get; init; } = 2;
    public Appearance Appearance { get; init; } = new();
    public TerminalPreferences Terminal {get;init;}=new();
    public ShellProfile[] Profiles { get; init; } = Defaults();
    public string DefaultProfile { get; init; } = "powershell";
    public string Language { get; init; } = "system";
    public bool RestoreWorkspace { get; init; } = true;
    public bool AutomaticallyCheckForUpdates { get; init; } = true;
    public WorkspaceState[] Workspaces { get; init; } = [];
    public double SftpPanelWidth { get; init; } = 380;
    public int ActiveTab { get; init; }
    public Dictionary<string, string> Shortcuts { get; init; } = new()
    {
        ["newTab"] = "Ctrl+Shift+T",
        ["split"] = "Ctrl+Shift+D",
        ["closePane"] = "Ctrl+Shift+W",
        ["nextTab"] = "Ctrl+Tab",
        ["settings"] = "Ctrl+Shift+S",
        ["copy"] = "Ctrl+Shift+C",
        ["paste"] = "Ctrl+Shift+V"
    };
    public static ShellProfile[] Defaults() =>
    [
        new() { Id = "powershell" },
        new() { Id = "cmd", Name = "cmd", Executable = LocalShell.Executable(false), Arguments = LocalShell.Arguments(false) }
    ];
    public ShellProfile Profile(string id) => Profiles.Single(p => p.Id == id);

    public void Validate(bool checkPaths = true)
    {
        static void Require(bool value, string message) { if (!value) throw new InvalidDataException(message); }
        Require(double.IsFinite(SftpPanelWidth) && SftpPanelWidth is >= 260 and <= 800,"SFTP panel width must be 260–800 DIP.");
        Require(Version is 1 or 2, "Unsupported settings version; this file must not be overwritten by this version of Ion.");
        Require(Appearance != null && Appearance.Theme is "dark" or "light" or "system" or "terminal", "Unsupported interface theme.");
        Require(Appearance!.TerminalThemeId!=null && Appearance.TerminalThemeId.Length<=160 && !Appearance.TerminalThemeId.Any(char.IsControl),"Invalid terminal theme ID.");
        Require(double.IsFinite(Appearance!.FontSize) && Appearance.FontSize is >= 10 and <= 32, "Font size must be 10–32.");
        Require(FontNames.IsValid(Appearance.FontFamily), "Invalid font family.");
        Require(Appearance.CursorStyle is "block" or "bar" or "underline" && Appearance.CursorBlink is "terminal" or "on" or "off", "Invalid cursor preferences.");
        Require(Terminal!=null,"Terminal preferences are missing.");Terminal!.Validate();
        Require(UILanguage.IsKnown(Language), "Unsupported language.");
        Require(Profiles != null && Profiles.Length is >= 1 and <= 16, "Use 1–16 shell profiles.");
        var ids = new HashSet<string>(StringComparer.Ordinal);
        foreach (var p in Profiles!)
        {
            Require(p != null && !string.IsNullOrWhiteSpace(p.Id) && p.Id.Length <= 64 && ids.Add(p.Id), "Profile IDs must be unique.");
            Require(!string.IsNullOrWhiteSpace(p!.Name) && p.Name.Length <= 64 && !p.Name.Any(char.IsControl), "Profile name is invalid.");
            Require(!string.IsNullOrWhiteSpace(p.Executable) && Path.IsPathFullyQualified(p.Executable) && !p.Executable.Contains('\0'), "Executable must be an absolute path.");
            Require(!string.IsNullOrWhiteSpace(p.Directory) && Path.IsPathFullyQualified(p.Directory) && !p.Directory.Contains('\0'), "Starting directory must be an absolute path.");
            Require(p.Arguments != null && p.Arguments.Length <= 128 && p.Arguments.All(a => a != null && a.Length <= 4000 && !a.Contains('\0')), "Arguments must be a bounded JSON string array.");
            Require(System.Text.Encoding.UTF8.GetByteCount(JsonSerializer.Serialize(p)) < 24000, "Profile exceeds the launch payload limit.");
            if (checkPaths) { Require(File.Exists(p.Executable), "Executable does not exist: " + p.Executable); Require(System.IO.Directory.Exists(p.Directory), "Starting directory does not exist: " + p.Directory); }
        }
        Require(ids.Contains(DefaultProfile), "Default profile is missing.");
        Require(Shortcuts != null && Shortcuts.Count == 7 && new AppSettings().Shortcuts.Keys.All(Shortcuts.ContainsKey), "Shortcut actions are incomplete.");
        var chords = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach (var chord in Shortcuts!.Values) Require(chords.Add(KeyChord.Parse(chord).Canonical), "Shortcuts must be unique.");
        Require(Workspaces != null && Workspaces.Length <= 12, "At most 12 tabs can be restored.");
        foreach (var w in Workspaces!) Require(w != null && !string.IsNullOrWhiteSpace(w.Title) && w.Title.Length <= 64 && !w.Title.Any(char.IsControl) && w.Direction is "columns" or "rows" && w.Profiles != null && w.Profiles.Length is >= 1 and <= 4 && w.Profiles.All(ids.Contains) && w.ActivePane >= 0 && w.ActivePane < w.Profiles.Length, "Saved workspace is invalid.");
        Require(ActiveTab >= 0 && ActiveTab < Math.Max(1, Workspaces.Length), "Active tab is invalid.");
    }
}

// Same representation for user configuration, UI routing and validation.
public readonly record struct KeyChord(byte Modifiers, string Key)
{
    public string Canonical => $"{Modifiers}:{Key}";
    public static KeyChord Parse(string value)
    {
        if (string.IsNullOrWhiteSpace(value)) throw new InvalidDataException("Empty shortcut.");
        string[] parts = value.Split('+', StringSplitOptions.TrimEntries); byte mods = 0;
        for (int i = 0; i < parts.Length - 1; i++)
        {
            byte flag = parts[i].ToLowerInvariant() switch { "shift" => 1, "ctrl" => 2, "alt" => 4, _ => throw new InvalidDataException("Use Ctrl/Shift/Alt shortcuts.") };
            if ((mods & flag) != 0) throw new InvalidDataException("Repeated shortcut modifier."); mods |= flag;
        }
        string key = parts[^1].ToUpperInvariant();
        if ((mods & 2) == 0 || !(key.Length == 1 && key[0] is >= 'A' and <= 'Z' || key == "TAB")) throw new InvalidDataException("Shortcut requires Ctrl and A–Z or Tab.");
        if (key is "C" or "V" && mods == 2) throw new InvalidDataException("Keep Ctrl+C / Ctrl+V available to the terminal; include Shift for app actions.");
        return new(mods, key);
    }
}

public sealed class AppPaths
{
    public string Data { get; }
    public string Settings => Path.Combine(Data, "settings.json");
    public string Logs => Path.Combine(Data, "logs");
    public AppPaths(string? data = null)
    {
        if (data != null && !Path.IsPathFullyQualified(data)) throw new ArgumentException("Data directory must be absolute.");
        Data = Path.GetFullPath(data ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Ion", "Windows"));
        System.IO.Directory.CreateDirectory(Data); System.IO.Directory.CreateDirectory(Logs);
    }
    public FileStream AcquireLock() => new(Path.Combine(Data, "instance.lock"), FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    readonly object logGate = new();
    public void Log(string kind, object data)
    {
        // Bounded local logs. Callers pass only event types/counts, never user content.
        try
        {
            lock (logGate)
            {
                string file = Path.Combine(Logs, "app-" + DateTime.UtcNow.ToString("yyyy-MM-dd") + ".jsonl");
                string line = JsonSerializer.Serialize(new { utc = DateTimeOffset.UtcNow, kind, data }) + Environment.NewLine;
                if (System.Text.Encoding.UTF8.GetByteCount(line) > 16384) return;
                if (File.Exists(file) && new FileInfo(file).Length + System.Text.Encoding.UTF8.GetByteCount(line) > 1024 * 1024)
                    File.Move(file, file + ".previous", true);
                File.AppendAllText(file, line);
                foreach (var old in System.IO.Directory.EnumerateFiles(Logs, "app-*.jsonl*").OrderByDescending(File.GetLastWriteTimeUtc).Skip(8)) File.Delete(old);
            }
        }
        catch (IOException) { } catch (UnauthorizedAccessException) { }

    }
}

public sealed record SettingsLoad(AppSettings Value, string? Warning = null, bool ReadOnly = false);
public sealed partial class SettingsStore(AppPaths paths)
{
    bool writable = true;
    public static readonly JsonSerializerOptions Json = new() { WriteIndented = true, PropertyNameCaseInsensitive = true, MaxDepth = 16 };
    public SettingsLoad Load()
    {
        writable = true;recoveredInvalid=false;observedEditable=null;
        if (!File.Exists(paths.Settings)) return new(new());
        try
        {
            if (new FileInfo(paths.Settings).Length > 1024 * 1024) throw new InvalidDataException("Settings exceed 1 MiB.");
            string text = File.ReadAllText(paths.Settings);
            using var raw = JsonDocument.Parse(text, new JsonDocumentOptions { MaxDepth = 16 });
            if (!raw.RootElement.TryGetProperty("Version", out var version) || version.GetInt32() is not (1 or 2)) { writable = false; return new(new(), "Unsupported settings version. Original file retained; saving is disabled.", true); }
            var document = System.Text.Json.Nodes.JsonNode.Parse(text) as System.Text.Json.Nodes.JsonObject ?? throw new InvalidDataException("Empty settings.");
            var value = ReadPersistedSettings(document);
            bool unknownLanguage=!UILanguage.IsKnown(value.Language);
            value=value with{Language=UILanguage.Normalize(value.Language)};value.Validate(false);value=Normalize(value);observedEditable=EditableProjection(System.Text.Json.Nodes.JsonNode.Parse(text)!.AsObject()); return new(value,unknownLanguage?"Unsupported interface language; English fallback is in use. Other settings are retained.":TerminalThemes.Missing(value.Appearance.TerminalThemeId) || TerminalThemes.Warning!=null ? UILanguage.Legacy("终端配色主题不可用，暂用兼容配色；原选择已保留。", "Terminal theme unavailable; legacy colors retained and original choice preserved.", value.Language):null);
        }
        catch (Exception ex) when (ex is JsonException or InvalidDataException or IOException or UnauthorizedAccessException or InvalidOperationException or FormatException)
        {
            try { File.Copy(paths.Settings, paths.Settings + ".invalid-" + Guid.NewGuid().ToString("N")); }
            catch (Exception backup) when (backup is IOException or UnauthorizedAccessException) { writable = false; return new(new(), "Settings could not be preserved. Saving is disabled.", true); }
            recoveredInvalid=true;return new(new(), "Invalid settings preserved as settings.json.invalid-*. Defaults loaded. " + ex.Message);
        }
    }
    static AppSettings Normalize(AppSettings value)=>value with{Version=2,Language=UILanguage.Normalize(value.Language),Appearance=value.Appearance with{LegacyTerminalLight=value.Appearance.LegacyTerminalLight??value.Appearance.Theme=="light",Theme="terminal"}};
    void SaveCore(AppSettings value)
    {
        if (!writable) throw new InvalidOperationException("Settings are read-only; original file retained.");
        value.Validate(false);value=Normalize(value);
        CheckOrdinarySave(value);var document=Document(value);WriteAtomic(System.Text.Encoding.UTF8.GetBytes(document.ToJsonString(Json)));observedEditable=EditableProjection(document);recoveredInvalid=false;
    }
    void WriteAtomic(byte[] bytes)
    {
        string temp = paths.Settings + "." + Guid.NewGuid().ToString("N") + ".tmp";
        try
        {
            using (var stream = new FileStream(temp, FileMode.CreateNew, FileAccess.Write, FileShare.None, 4096, FileOptions.WriteThrough)) { stream.Write(bytes); stream.Flush(true); }
            if (File.Exists(paths.Settings)) File.Replace(temp, paths.Settings, paths.Settings + ".bak"); else File.Move(temp, paths.Settings);
        }
        finally { if (File.Exists(temp)) File.Delete(temp); }
    }
}
