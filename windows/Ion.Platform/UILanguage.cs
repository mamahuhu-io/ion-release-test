using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace Ion.Platform;

public sealed record UILanguageChoice(string Id,string NativeName);

// Stable language identity is separate from labels and from the saved preference.
public static class UILanguage
{
    public static IReadOnlyList<UILanguageChoice> Supported {get;}=Array.AsReadOnly<UILanguageChoice>([
        new("zh-CN","简体中文"),new("en-US","English"),new("ja","日本語"),new("zh-Hant","繁體中文"),new("de","Deutsch"),new("fr","Français"),new("es","Español"),new("pt-BR","Português (Brasil)"),new("ko","한국어"),new("ru","Русский")]);
    // Captured before any UI-language override; never change process culture to select UI text.
    static readonly string[] systemLanguages=CaptureSystemLanguages();
    static string[] CaptureSystemLanguages()
    {
        if(OperatingSystem.IsWindows())
        {
            try{return WindowsLanguages();}catch{/* Culture is a safe fallback when the OS API is unavailable. */}
        }
        return [CultureInfo.CurrentUICulture.Name];
    }
    static string[] WindowsLanguages()
    {
        uint count=0,length=0;
        if(!GetUserPreferredUILanguages(8,ref count,null,ref length)||length==0)return [CultureInfo.CurrentUICulture.Name];
        var buffer=new char[length];
        return GetUserPreferredUILanguages(8,ref count,buffer,ref length)?new string(buffer).Split('\0',StringSplitOptions.RemoveEmptyEntries):[CultureInfo.CurrentUICulture.Name];
    }
    [System.Runtime.InteropServices.DllImport("kernel32.dll",CharSet=System.Runtime.InteropServices.CharSet.Unicode,SetLastError=true)]
    [return:System.Runtime.InteropServices.MarshalAs(System.Runtime.InteropServices.UnmanagedType.Bool)]
    static extern bool GetUserPreferredUILanguages(uint flags,ref uint count,[System.Runtime.InteropServices.Out]char[]? languages,ref uint length);
    public static string? Match(string? value)
    {
        if(string.IsNullOrWhiteSpace(value)||value.Length>64||!Regex.IsMatch(value.Replace('_','-'),@"^[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{1,8})*$"))return null;
        var parts=value.Replace('_','-').ToLowerInvariant().Split('-');
        if(parts[0]=="zh")return parts.Any(p=>p is "hant" or "tw" or "hk" or "mo")?"zh-Hant":"zh-CN";
        if(parts[0]=="en")return "en-US";
        if(parts[0]=="pt")return "pt-BR";
        return Supported.FirstOrDefault(l=>l.Id.Equals(parts[0],StringComparison.OrdinalIgnoreCase))?.Id;
    }
    public static string Normalize(string? preference)=>string.Equals(preference,"system",StringComparison.OrdinalIgnoreCase)?"system":Match(preference)??"en-US";
    public static bool IsKnown(string? preference)=>string.Equals(preference,"system",StringComparison.OrdinalIgnoreCase)||Match(preference)!=null;
    public static string Resolve(string? preference,IEnumerable<string>? preferredLanguages=null)
    {
        string normalized=Normalize(preference);
        if(normalized!="system")return normalized;
        foreach(string language in preferredLanguages??systemLanguages)if(Match(language) is{} found)return found;
        return "en-US";
    }
    public static string NativeName(string preference)=>Supported.First(l=>l.Id==Resolve(preference)).NativeName;
    static string current=Resolve("system");
    public static string Current {get=>current;set=>current=Resolve(value);}
    static readonly Lazy<IReadOnlyDictionary<string,IReadOnlyDictionary<string,string>>> resources=new(()=>
    {
        var assembly=typeof(UILanguage).Assembly;var result=new Dictionary<string,IReadOnlyDictionary<string,string>>(StringComparer.Ordinal);
        foreach(var language in Supported)
        {
            using var stream=assembly.GetManifestResourceStream($"Ion.Platform.Resources.Localization.{language.Id}.json")??throw new InvalidDataException("Missing language resource: "+language.Id);
            result[language.Id]=new System.Collections.ObjectModel.ReadOnlyDictionary<string,string>(JsonSerializer.Deserialize<Dictionary<string,string>>(stream)??throw new InvalidDataException("Invalid language resource"));
        }
        return result;
    });
    public static IReadOnlyDictionary<string,string> Catalog(string language)=>resources.Value[Resolve(language)];
    public static string Text(string key,string? language=null)
    {
        var catalog=Catalog(language??Current);
        return catalog.TryGetValue(key,out string? value)?value:Catalog("en-US").GetValueOrDefault(key,key);
    }
    public static string Format(string key,params object[] values)=>string.Format(CultureInfo.InvariantCulture,Text(key),values);
    public static string L(string chinese,string english)=>Legacy(chinese,english,Current);
    public static string Legacy(string chinese,string english,string? language)
    {
        string resolved=Resolve(language);
        if(resolved=="zh-CN")return chinese;
        // Resolve authored messages without applying translation to user-provided data.
        return Text("legacy."+english,resolved) is{} translated&&translated!="legacy."+english?translated:english;
    }
    public static string F(FormattableString chinese, FormattableString english, string? language = null)
    {
        string resolved = Resolve(language ?? Current);
        if (resolved == "zh-CN") return chinese.ToString(CultureInfo.CurrentCulture);

        string key = "format." + english.Format;
        string template = Catalog(resolved).GetValueOrDefault(key, english.Format);
        return string.Format(CultureInfo.CurrentCulture, template, english.GetArguments());
    }

    public static string[] Placeholders(string text)=>Regex.Matches(text,@"(?<!\{)\{(\d+)(?:[^{}]*)\}(?!\})").Select(m=>m.Groups[1].Value).Order().ToArray();
}

public sealed class UILanguagePreferences
{
    readonly SettingsStore store;readonly Func<AppSettings> committedSettings;
    public string Selection {get;private set;}
    public string RunningLanguage {get;}
    public string TargetLanguage=>UILanguage.Resolve(Selection);
    public bool RequiresReopen=>TargetLanguage!=RunningLanguage;
    public UILanguagePreferences(SettingsStore store,Func<AppSettings> committedSettings)
    {this.store=store;this.committedSettings=committedSettings;Selection=UILanguage.Normalize(committedSettings().Language);RunningLanguage=UILanguage.Resolve(Selection);}
    public void RefreshSelection(string preference)=>Selection=UILanguage.Normalize(preference);
    public void Select(string preference)
    {
        if(!UILanguage.IsKnown(preference))throw new InvalidDataException("Unsupported language preference.");
        string normalized=UILanguage.Normalize(preference);
        if(normalized==Selection)return;
        store.SaveLanguage(normalized,committedSettings());Selection=normalized;
    }
}
