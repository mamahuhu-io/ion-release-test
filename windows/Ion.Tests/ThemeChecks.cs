using Ion.Platform;
using Ion.NativeBridge;
using System.Text.Json;
static class ThemeChecks
{
    static void Check(bool value,string label){if(!value)throw new Exception(label);Console.WriteLine("PASS "+label);}
    static TerminalThemeV1 Native(TerminalTheme t)=>TerminalThemeV1.Create(t.Foreground,t.Background,t.CursorBackground,t.CursorForeground,t.SelectionBackground,t.SelectionForeground,t.Palette);
    internal static void Run()
    {
        Check(TerminalThemes.Warning==null && TerminalThemes.All.Count==463,"shared pinned theme catalog loads all 463 themes");
        var gruv=TerminalThemes.Search("gruvbox dark").First(t=>t.Name=="Gruvbox Dark");
        Check(gruv.Background==0x282828 && gruv.Palette[1]==0xcc241d && gruv.CursorForeground==0x282828,"known shared theme RGB values match source");
        Check(TerminalThemes.Search("impossible-theme-match-918").Length==0,"theme search has deterministic empty state");
        var legacy=JsonSerializer.Deserialize<Appearance>("{\"Theme\":\"light\"}")!;
        Check(legacy.TerminalThemeId=="" && legacy.Background==0xf5f6f8 && legacy.Foreground==0x202530,"old appearance JSON retains exact colors");
        Check((legacy with{LegacyTerminalLight=true,Theme="dark"}).Background==legacy.Background,"saved legacy palette is independent from interface appearance");
        var missing=legacy with{TerminalThemeId="ghostty:Unavailable"};
        Check(missing.Background==legacy.Background && missing.TerminalThemeId!="","missing theme falls back without discarding ID");
        using var terminal=new Terminal(32,4);terminal.Feed("\x1b[31mR\x1b[38;5;196mI\x1b[38;2;1;2;3mT\x1b[0mD");
        terminal.Theme(Native(gruv));var f=terminal.ReadFrame();
        Check(f.Cells.First(c=>c.Text=="R").Fg==gruv.Palette[1] && f.Cells.First(c=>c.Text=="I").Fg==0xff0000 && f.Cells.First(c=>c.Text=="T").Fg==0x010203 && f.Cells.First(c=>c.Text=="D").Fg==gruv.Foreground,"existing ANSI, indexed, RGB and default output recolors without clearing");
        Check(f.Background==gruv.Background && f.CursorColor==gruv.CursorBackground,"frame exposes theme background and cursor");
        terminal.Feed("\x1b]4;1;#998877\x07\x1b]10;#556677\x07\x1b]12;#112233\x07");
        var light=TerminalThemes.All.First(t=>t.IsLight);terminal.Theme(Native(light));f=terminal.ReadFrame();
        Check(f.Cells.First(c=>c.Text=="R").Fg==0x998877 && f.Cells.First(c=>c.Text=="D").Fg==0x556677 && f.CursorColor==0x112233,"application OSC overrides survive theme change");
        terminal.Feed("\x1b]104;1\x07\x1b]110\x07\x1b]112\x07");f=terminal.ReadFrame();
        Check(f.Cells.First(c=>c.Text=="R").Fg==light.Palette[1] && f.Cells.First(c=>c.Text=="D").Fg==light.Foreground,"OSC reset resolves current theme defaults");
        terminal.Theme(Native(gruv));Check(terminal.ReadFrame().Cells.First(c=>c.Text=="D").Fg==gruv.Foreground,"reset colors continue following future themes");
        var invalid=Native(light);invalid.Version=2;bool refused=false;try{terminal.Theme(invalid);}catch(InvalidOperationException){refused=true;}
        Check(refused && terminal.ReadFrame().Background==gruv.Background,"invalid theme ABI leaves prior colors intact");
    }
}
