using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;
public partial class App
{
    async Task CheckU5c()
    {
        async Task Wait(Func<bool> test,string label)
        {var until=DateTime.UtcNow.AddSeconds(15);while(DateTime.UtcNow<until){if(test()){paths.Log("u5c-check",new{passed=true,label});return;}await Task.Delay(100);}throw new Exception("Theme acceptance: "+label);}
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {if(node is T match)yield return match;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var c in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return c;}
        var original=settings;var retained=CurrentWorkspace!;var retainedTab=(TabViewItem)tabs.SelectedItem;var retainedPane=retained.Active;
        retainedPane.SendCommand("echo U5C_PRESERVED");await Wait(()=>retainedPane.Snapshot().Split(Environment.NewLine).Any(l=>l=="U5C_PRESERVED"),"existing shell marker received");
        NewTab(new(){Title="U5c temporary",Profiles=["cmd"]});var temporary=CurrentWorkspace!;var tab=(TabViewItem)tabs.SelectedItem;
        await Wait(()=>temporary.Active.Rendered,"second live session ready");
        string id="ghostty:Gruvbox Dark";uint before=temporary.Active.ThemeFrame().Background;
        await ShowSettings();var editor=settingsWindow!;editor.SelectAcceptance(1);await Task.Delay(100);
        var picker=editor.ThemePickerAcceptance;picker.Search("no-match-918");await Wait(()=>picker.MatchCount==0,"theme search empty state");picker.Search("Gruvbox Dark");await Wait(()=>picker.MatchCount>0,"theme search matches");picker.Select(id);
        if(settings.Appearance.TerminalThemeId!=original.Appearance.TerminalThemeId || temporary.Active.ThemeFrame().Background!=before)throw new Exception("Preview changed live sessions");
        await editor.DiscardAcceptance();FocusSelected();await Wait(()=>temporary.Active.InputFocused,"discard returns terminal input");
        if(settings.Appearance.TerminalThemeId!=original.Appearance.TerminalThemeId)throw new Exception("Discard saved theme");
        await ShowSettings();editor=settingsWindow!;editor.SelectAcceptance(1);picker=editor.ThemePickerAcceptance;picker.Select(id);if(!await editor.SaveAcceptance())throw new Exception("Native theme save failed");await editor.RequestClose();
        var theme=TerminalThemes.Resolve(id,false);
        await Wait(()=>Workspaces.All(w=>w.Active.ThemeFrame().Background==theme.Background),"saved theme updates active and hidden sessions");
        if(store.Load().Value.Appearance.TerminalThemeId!=id || !retainedPane.Snapshot().Contains("U5C_PRESERVED") || !retained.Running || !temporary.Running)throw new Exception("Theme save lost state");
        var light=TerminalThemes.All.First(t=>t.IsLight);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=light.Id}});
        await Wait(()=>root.RequestedTheme==ElementTheme.Light && retainedPane.ThemeFrame().Background==light.Background,"window follows light terminal theme");
        ApplyAndSave(Capture() with{Appearance=settings.Appearance with{TerminalThemeId=id}});
        await Wait(()=>root.RequestedTheme==ElementTheme.Dark && window.AppWindow.TitleBar.ButtonBackgroundColor==TerminalView.Brush(theme.Background).Color,"dark theme updates chrome after light theme");
        tabs.SelectedItem=retainedTab;tabs.TabItems.Remove(tab);temporary.Dispose();ApplyAndSave(original);FocusSelected();
        await Wait(()=>retainedPane.InputFocused && retainedPane.Snapshot().Contains("U5C_PRESERVED"),"theme changes preserve original shell and output");
        paths.Log("u5c-acceptance",new{passed=true,phase="search-preview-cancel-save-live-colors"});
    }
}
