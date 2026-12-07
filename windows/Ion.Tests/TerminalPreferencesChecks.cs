using Ion.Platform;
using Ion.NativeBridge;
using System.Text.Json.Nodes;
static class TerminalPreferencesChecks
{
    public static void Run(string root)
    {
        int n=0;void Check(bool value,string name){if(!value)throw new Exception(name);n++;Console.WriteLine("PASS "+name);}
        void Reject(Action action,string name){try{action();}catch(Exception ex)when(ex is InvalidDataException or InvalidOperationException){Check(true,name);return;}throw new Exception(name);}
        var paths=new AppPaths(root);var store=new SettingsStore(paths);var initial=store.Load().Value;
        Check(initial.Terminal.ClipboardRead=="deny"&&initial.Terminal.ClipboardWrite=="deny"&&initial.Terminal.PasteProtection,"old settings acquire safe clipboard defaults");
        Check(initial.Terminal.ScrollbackMiB==10,"history default is explicitly MiB not lines");
        foreach(var p in new[]{new TerminalPreferences{ScrollbackMiB=257},new(){ClipboardRead="bad"},new(){ClipboardWrite="bad"},new(){ConfirmClose="bad"},new(){CommandNotificationSeconds=0},new(){CommandNotificationAction="toast"},new(){Bell="bad"}})Reject(p.Validate,"invalid preference rejected");
        var edited=initial with{Terminal=new(){CopyOnSelect=true,ScrollbackMiB=0,ClipboardWrite="ask",ConfirmClose="command"},Appearance=initial.Appearance with{CursorStyle="bar",CursorBlink="on"}};store.Save(edited);var saved=store.Load().Value;
        Check(saved.Terminal==edited.Terminal&&saved.Appearance.CursorStyle=="bar","preferences and cursor round trip");
        var draft=new SettingsDraft(saved);draft.Terminal=draft.Terminal with{InheritTabDirectory=false};Check(draft.IsDirty&&saved.Terminal.CopyOnSelect&&draft.Merge(saved).Terminal.InheritTabDirectory==false,"draft preferences are independent and merged");
        draft.Terminal=draft.Terminal with{ScrollbackMiB=uint.MaxValue};Check(draft.Validate(saved,[]).ContainsKey("terminalPreferences"),"invalid terminal draft is blocked inline");
        Check(!TerminalPreferences.NeedsPasteConfirmation("echo safe\tvalue")&&TerminalPreferences.NeedsPasteConfirmation("echo one\necho two")&&TerminalPreferences.NeedsPasteConfirmation("echo\r")&&TerminalPreferences.NeedsPasteConfirmation("\u001b[201~"),"paste protection detects multiline and escape controls");
        string uri=new Uri(root+Path.DirectorySeparatorChar).AbsoluteUri;Check(TerminalPreferences.LocalDirectory(uri,false)!=null,"existing local directory accepted");
        Check(TerminalPreferences.LocalDirectory("file://"+Environment.MachineName+"/"+new Uri(root+Path.DirectorySeparatorChar).AbsolutePath.TrimStart('/'),false)!=null,"PowerShell machine-host file URI resolves locally");
        Check(TerminalPreferences.LocalDirectory(uri,true)==null&&TerminalPreferences.LocalDirectory("file://remote/share",false)==null&&TerminalPreferences.LocalDirectory("file:///Z:/does-not-exist",false)==null,"remote UNC and missing directories rejected");
        foreach(string mode in new[]{"always","command","never"}){var policy=new TerminalPreferences{ConfirmClose=mode};Check(policy.NeedsClose(false,false,true)&&policy.NeedsClose(true,true,true),"file tasks always protected "+mode);Check(policy.NeedsClose(true,false,false)==(mode=="always")&&policy.NeedsClose(true,true,false)==(mode!="never"),"session close policy "+mode);}
        string export=SettingsExport.Create(edited with{Profiles=[edited.Profiles[0] with{Arguments=["PUBLIC-SECRET-TOKEN"]}],Workspaces=[new(){Title="PUBLIC-PRIVATE-LABEL"}]});Check(!export.Contains("PUBLIC-SECRET")&&!export.Contains("PUBLIC-PRIVATE")&&JsonNode.Parse(export)!["platform"]!.GetValue<string>()=="windows","export excludes shell arguments workspaces and credentials");
        using var terminal=new Terminal(scrollbackBytes:0);terminal.External();terminal.Cursor("bar",false);Check(terminal.ReadFrame().CursorStyle=="bar","configured cursor reaches frame");terminal.Feed("\u001b[3 q");Check(terminal.ReadFrame().CursorStyle=="underline"&&terminal.ReadFrame().CursorBlink,"application overrides cursor");terminal.Cursor("block",false);Check(terminal.ReadFrame().CursorStyle=="underline","settings preserve explicit application cursor");terminal.Feed("\u001b[0 q");Check(terminal.ReadFrame().CursorStyle=="block"&&!terminal.ReadFrame().CursorBlink,"application default restores configured cursor");
        terminal.Feed("\u001b[?12h");terminal.Cursor("bar",false);Check(terminal.ReadFrame().CursorBlink,"application blink mode survives settings application");terminal.Feed("\u001b[0 q");
        terminal.Feed("\a\a\u001b]133;C;cmdline_url=PUBLIC\a");Thread.Sleep(50);terminal.Feed("\u001b]133;D\a\u001b]133;A\a");var m=terminal.Metadata();Check(m.Bells==2&&m.Commands==1&&m.CommandDurationMs>=20&&!m.CommandRunning,"BEL and completed command counters survive polling gaps");
        terminal.Feed("\u001b]52;c;UFVCTElD\a\u001b]52;c;?\a");Check(terminal.DrainEvents().SequenceEqual(new[]{"UFVCTElD","?"})&&terminal.DrainEvents().Length==0,"OSC52 requests copy and drain exactly once");
        terminal.Feed(string.Concat(Enumerable.Repeat("\u001b]52;c;?\a",8)));Check(terminal.DrainEvents().Length==4,"host request queue bounded under output flood");terminal.Feed("\u001b]52;p;?\a");Check(terminal.DrainEvents().Length==0,"unsupported clipboard selection ignored");
        terminal.Feed("\u001b]52;c;\xff\a");Check(terminal.DrainEvents().Length==0,"non-base64 host request rejected without poisoning JSON");
        terminal.Reply(System.Text.Encoding.ASCII.GetBytes("\u001b]52;c;\a"));Check(System.Text.Encoding.ASCII.GetString(terminal.DrainOutput())=="\u001b]52;c;\a","clipboard reply uses external transport without paste encoding");
        Reject(()=>{using var invalid=new Terminal(scrollbackBytes:268435457);},"native history allocation budget is bounded");
        Check(Renderer.Fonts().Length>0&&Renderer.Fonts().All(FontNames.IsValid),"DirectWrite enumerates installed monospace families");
        Console.WriteLine("TERMINAL_PREFERENCES_CHECKS="+n);
    }
}
