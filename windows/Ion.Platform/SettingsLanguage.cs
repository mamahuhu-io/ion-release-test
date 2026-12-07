using System.Text;
using System.Text.Json;
using System.Text.Json.Nodes;
namespace Ion.Platform;

public sealed partial class SettingsStore
{
    readonly object settingsGate=new();
    string? independentlySavedLanguage;
    public bool HasIndependentLanguage=>independentlySavedLanguage!=null;
    // Every subsequent normal save merges the newest persisted language, including
    // layout autosaves and a settings draft opened before a language change.
    public void Save(AppSettings value)
    {
        lock(settingsGate)
        {
            if(!writable)throw new InvalidOperationException("Settings are read-only; original file retained.");
            if(independentlySavedLanguage!=null)
            {
                var document=ReadLanguageDocument(value with{Language=independentlySavedLanguage});
                value=value with{Language=UILanguage.Normalize(ReadPersistedSettings(document).Language)};
            }
            SaveCore(value);
        }
    }
    public void SaveRuntime(AppSettings value)
    {
        lock(settingsGate)
        {
            if(File.Exists(paths.Settings)&&!recoveredInvalid)value=value with{Language=UILanguage.Normalize(ReadPersistedSettings(ReadLanguageDocument(value)).Language)};
            SaveCore(value);
        }
    }
    public void SaveLanguage(string preference,AppSettings committedSettings)
    {
        if(!UILanguage.IsKnown(preference))throw new InvalidDataException("Unsupported language preference.");
        lock(settingsGate)
        {
            if(!writable)throw new InvalidOperationException("Settings are read-only; original file retained.");
            var document=ReadLanguageDocument(committedSettings);
            string normalized=UILanguage.Normalize(preference);
            document["Language"]=normalized;
            // Patch only the language property. Preserve persisted workspace,
            // external changes and unknown fields; never serialize UI drafts here.
            WriteAtomic(Encoding.UTF8.GetBytes(document.ToJsonString(Json)));
            independentlySavedLanguage=normalized;
        }
    }
    // Files written before language preferences existed implicitly used Simplified Chinese.
    // Only an absent settings file gets the new system-language default. Loading does not rewrite it.
    static AppSettings ReadPersistedSettings(JsonObject document)
    {
        var value=document.Deserialize<AppSettings>(Json)??throw new InvalidDataException("Empty settings.");
        return document.Any(pair=>pair.Key.Equals("Language",StringComparison.OrdinalIgnoreCase))
            ? value : value with{Language="zh-CN"};
    }
    JsonObject ReadLanguageDocument(AppSettings baseline)
    {
        if(!File.Exists(paths.Settings)){baseline.Validate(false);return (JsonObject)JsonSerializer.SerializeToNode(baseline,Json)!;}
        if(new FileInfo(paths.Settings).Length>1024*1024)throw new InvalidDataException("Settings exceed 1 MiB.");
        var document=JsonNode.Parse(File.ReadAllText(paths.Settings),new JsonNodeOptions{PropertyNameCaseInsensitive=true},new JsonDocumentOptions{MaxDepth=16}) as JsonObject??throw new InvalidDataException("Invalid settings document.");
        if(document["Version"]?.GetValue<int>() is not (1 or 2)){writable=false;throw new InvalidOperationException("Unsupported settings version. Original file retained.");}
        var value=ReadPersistedSettings(document);
        (value with{Language=UILanguage.Normalize(value.Language)}).Validate(false);
        return document;
    }
}
