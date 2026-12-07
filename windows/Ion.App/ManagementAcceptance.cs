using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

public partial class App
{
    // Runs only inside the explicit, isolated W2 desktop acceptance workflow.
    async Task CheckU4()
    {
        async Task Wait(Func<bool> condition,string label)
        {var until=DateTime.UtcNow.AddSeconds(15);while(DateTime.UtcNow<until){if(condition()){paths.Log("u4-check",new{passed=true,label});return;}await Task.Delay(100);}throw new Exception("U4: "+label);}
        var original=settings;
        foreach(var language in new[]{"zh-CN","en-US"})foreach(var theme in new[]{"dark","light"})
        {
            ApplyAndSave(settings with{Language=language,Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId="",LegacyTerminalLight=theme=="light"}});
            await ShowSettings();var editor=settingsWindow!;editor.SelectAcceptance(2);await Task.Delay(100);
            if(editor.SectionCountAcceptance!=4)throw new Exception("Native settings sections missing");
            var fields=editor.ShortcutsAcceptance.Values.ToArray();string edit=fields[0].Text;fields[0].Text=fields[1].Text;
            await Wait(()=>!editor.CanSaveAcceptance,"invalid shortcut disables native save");
            if(settings.Shortcuts.Values.Distinct().Count()!=settings.Shortcuts.Count)throw new Exception("Invalid settings committed");
            fields[0].Text=edit;editor.SelectAcceptance(0);editor.ResizeAcceptance(760,520);await Task.Delay(100);editor.SelectAcceptance(2);
            await Wait(()=>editor.CompactAcceptance,"minimum native settings uses compact selector");
            if(fields[0].Text!=edit)throw new Exception("Navigation lost shortcut draft");
            if(root.RequestedTheme!=(theme=="light"?ElementTheme.Light:ElementTheme.Dark))throw new Exception("Theme mismatch");
            await editor.DiscardAcceptance();FocusSelected();await Wait(()=>CurrentWorkspace!.Active.InputFocused,"settings restores terminal focus");
        }
        ApplyAndSave(original);
        await ShowSSH();if(sshManager?.NativeWindow==null||shell.TerminalHost.Visibility!=Visibility.Visible)throw new Exception("SSH manager is not an independent native window");sshManager.CloseWindow(true);
        await ShowVaultSync();if(vaultWindow==null||shell.TerminalHost.Visibility!=Visibility.Visible)throw new Exception("Vault sync is not an independent native window");vaultWindow.ClosePermanently();FocusSelected();
        // Exercise the page close gate while busy, without touching a real network operation.
        bool busy=true,cancelled=false;var gate=PresentServicePage(new ContentDialog{Title="U4 cancellation gate",Content=new TextBlock{Text="Public acceptance"}},null,()=>busy,()=>cancelled=true);
        closePage!();if(!cancelled || gate.IsCompleted)throw new Exception("busy page closed before drain");busy=false;closePage!();await gate;
        paths.Log("u4-acceptance",new{passed=true,phase="management-validation-theme-language-focus"});
    }
}
