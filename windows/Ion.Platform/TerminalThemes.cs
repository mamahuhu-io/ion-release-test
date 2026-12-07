using System.Text.Json;
namespace Ion.Platform;

public sealed record TerminalTheme
{
    public required string Id {get;init;}
    public required string Name {get;init;}
    public string SourceSha256 {get;init;}="";
    public required uint Foreground {get;init;}
    public required uint Background {get;init;}
    public required uint CursorBackground {get;init;}
    public required uint CursorForeground {get;init;}
    public required uint SelectionBackground {get;init;}
    public required uint SelectionForeground {get;init;}
    public required uint[] Palette {get;init;}
    public bool IsLight=>.2126*((Background>>16)&255)+.7152*((Background>>8)&255)+.0722*(Background&255)>140;
    public override string ToString()=>Name;
}
public static class TerminalThemes
{
    sealed record Catalog(int Version,string PackageHash,string Source,TerminalTheme[] Themes);
    static readonly Lazy<(TerminalTheme[] Items,string? Error)> catalog=new(Load);
    public static IReadOnlyList<TerminalTheme> All=>catalog.Value.Items;
    public static string? Warning=>catalog.Value.Error;
    static readonly uint[] defaults=[0x1d1f21,0xcc6666,0xb5bd68,0xf0c674,0x81a2be,0xb294bb,0x8abeb7,0xc5c8c6,0x666666,0xd54e53,0xb9ca4a,0xe7c547,0x7aa6da,0xc397d8,0x70c0b1,0xeaeaea];
    public static TerminalTheme Legacy(bool light)=>new(){Id="",Name=light?"Ion Light (legacy)":"Ion Dark (legacy)",Foreground=light?0x202530u:0xd8dee9u,Background=light?0xf5f6f8u:0x101420u,CursorBackground=light?0x202530u:0xd8dee9u,CursorForeground=light?0xf5f6f8u:0x101420u,SelectionBackground=0x345779,SelectionForeground=0xffffff,Palette=(uint[])defaults.Clone()};
    public static TerminalTheme Resolve(string id,bool legacyLight)=>All.FirstOrDefault(t=>t.Id==id)??Legacy(legacyLight);
    public static bool Missing(string id)=>id.Length>0 && !All.Any(t=>t.Id==id);
    public static TerminalTheme[] Search(string query)=>All.Where(t=>t.Name.Contains(query.Trim(),StringComparison.OrdinalIgnoreCase)).ToArray();
    static (TerminalTheme[],string?) Load()
    {
        try
        {
            using var stream=typeof(TerminalThemes).Assembly.GetManifestResourceStream("Ion.Platform.Resources.themes.json")??throw new InvalidDataException();
            var data=JsonSerializer.Deserialize<Catalog>(stream)??throw new InvalidDataException();
            if(data.Version!=1 || data.Themes.Length is <1 or >2000 || data.Themes.Select(t=>t.Id).Distinct(StringComparer.OrdinalIgnoreCase).Count()!=data.Themes.Length)throw new InvalidDataException();
            foreach(var t in data.Themes)if(!t.Id.StartsWith("ghostty:",StringComparison.Ordinal) || t.Id.Length>160 || string.IsNullOrWhiteSpace(t.Name) || t.Name.Any(char.IsControl) || t.Palette.Length!=16 || t.Palette.Concat(new[]{t.Foreground,t.Background,t.CursorBackground,t.CursorForeground,t.SelectionBackground,t.SelectionForeground}).Any(c=>c>0xffffff))throw new InvalidDataException();
            return(data.Themes,null);
        }
        catch(Exception e) when(e is IOException or JsonException or InvalidDataException or ArgumentException or NullReferenceException){return([],"Built-in themes unavailable; legacy colors retained.");}
    }
}
