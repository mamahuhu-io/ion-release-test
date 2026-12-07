using Ion.Platform;
using System.Text.Json;

static class SettingsChecks
{
    static void Check(bool value, string label) { if (!value) throw new Exception(label); Console.WriteLine("PASS " + label); }
    static void Rejected(Action action, string label)
    {
        try { action(); } catch (Exception e) when (e is InvalidDataException or InvalidOperationException) { Console.WriteLine("PASS " + label); return; }
        throw new Exception(label);
    }
    public static void Run()
    {
        string directory = Path.Combine(Path.GetTempPath(), "Ion-W2-tests-中文 " + Guid.NewGuid().ToString("N"));
        try
        {
            var paths = new AppPaths(directory); var store = new SettingsStore(paths); var settings = store.Load().Value; settings.Validate();
            using (paths.AcquireLock())
            {
                bool locked = false; try { using var second = paths.AcquireLock(); } catch (IOException) { locked = true; }
                Check(locked, "same data directory cannot be opened twice");
                using var other = new AppPaths(Path.Combine(directory, "independent")).AcquireLock();
            }
            settings = settings with { Appearance = new() { Theme = "light", FontSize = 18 }, Workspaces = [new() { Title = "中文 tab", AutomaticTitle = false, Profiles = ["powershell", "cmd"], Direction = "rows", ActivePane = 1 }], Shortcuts = new(settings.Shortcuts) { ["newTab"] = "Ctrl+Alt+T" } };
            store.Save(settings); var reloaded = store.Load();
            Check(reloaded.Warning == null && reloaded.Value.Workspaces[0].ActivePane == 1 && reloaded.Value.Workspaces[0].AutomaticTitle == false && reloaded.Value.Appearance.FontSize == 18 && reloaded.Value.Shortcuts["newTab"] == "Ctrl+Alt+T", "settings, shortcuts and split layout round trip in Unicode path");
            store.Save(settings with { Language = "en-US" }); Check(File.Exists(paths.Settings + ".bak") && store.Load().Value.Language == "en-US", "atomic replacement keeps previous settings backup");
            var duplicate = settings with { Shortcuts = new(settings.Shortcuts) { ["newTab"] = "Ctrl+Shift+D" } }; Rejected(() => duplicate.Validate(), "duplicate shortcuts rejected");
            Rejected(() => (settings with { Appearance = new() { FontSize = double.NaN } }).Validate(), "nonfinite font size rejected");
            Rejected(() => (settings with { Workspaces = [new() { Profiles = ["missing"] }] }).Validate(), "dangling profile reference rejected");
            Rejected(() => (settings with { Profiles = [settings.Profiles[0] with { Executable = "cmd.exe" }] }).Validate(), "relative executable path rejected");
            Rejected(() => KeyChord.Parse("Ctrl+C"), "terminal Ctrl+C cannot be stolen by app shortcut");
            var old=settings with{Version=1,Appearance=new(){Theme="light"}};string oldText=JsonSerializer.Serialize(old,SettingsStore.Json);File.WriteAllText(paths.Settings,oldText);
            var migrated=store.Load();Check(migrated.Value.Appearance.Theme=="terminal" && migrated.Value.Version==2 && migrated.Value.Appearance.LegacyTerminalLight==true && migrated.Value.Appearance.Background==0xf5f6f8 && File.ReadAllText(paths.Settings)==oldText,"v1 load migrates colors in memory without rewriting original");
            store.Save(migrated.Value);Check(File.ReadAllText(paths.Settings+".bak")==oldText && store.Load().Value.Version==2,"v2 save retains original v1 settings backup");
            File.WriteAllText(paths.Settings, "{broken"); var recovered = store.Load();
            Check(recovered.Warning != null && Directory.GetFiles(directory, "settings.json.invalid-*").Any(p => File.ReadAllText(p) == "{broken") && File.ReadAllText(paths.Settings) == "{broken", "corrupt settings preserved before defaults are returned");
            store.Save(settings); File.WriteAllText(paths.Settings, "{\"Version\":99}"); var future = store.Load();
            Check(future.ReadOnly, "future settings version is read-only"); Rejected(() => store.Save(settings), "future version cannot be silently overwritten");
            Check(File.ReadAllText(paths.Settings) == "{\"Version\":99}", "future settings bytes retained");
        }
        finally { if (Directory.Exists(directory)) Directory.Delete(directory, true); }
    }
}
