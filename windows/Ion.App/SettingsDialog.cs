using Ion.Platform;
using Microsoft.UI.Xaml;
namespace Ion.App;
public partial class App
{
    internal sealed record SettingChoice(string Value,string Label){public override string ToString()=>Label;}
    SettingsWindow? settingsWindow;
    async Task ShowSettings()
    {
        if(closing||dialogOpen)return;
        if(settingsWindow!=null){settingsWindow.Activate();return;}
        try
        {
            var editor=new SettingsWindow(window,store,paths,languagePreferences??=new(store,()=>settings),Capture,()=>Workspaces.SelectMany(w=>w.State.Profiles),
                (draft,review)=>{var candidate=draft.Merge(Capture());ApplyAndSave(candidate,review);return settings;},ReloadSettings,readOnly,FileDialogState,()=>_ = ShowSSH(),()=>_ = ShowVaultTools(),()=>{settingsWindow=null;FocusSelected();});
            settingsWindow=editor;editor.ApplyTheme(root,chromeBrushes);await editor.Show();
            if(settingsLanguageObserver!=null){await settingsLanguageObserver(editor.LanguagePicker,editor.LanguageStatus,editor.FontSizeControl);await editor.Completion;}
        }
        catch(Exception ex){settingsWindow?.ClosePermanently();settingsWindow=null;if(settingsLanguageObserver!=null||Environment.GetCommandLineArgs().Contains("--st2-acceptance"))throw;ShowError(T("无法打开设置，请检查配置文件。","Could not open settings. Check the configuration file.")+" "+ex.GetType().Name);}
    }
    AppSettings ReloadSettings()
    {
        var loaded=store.ReadForReload(Capture());
        var runtime=Capture();var candidate=loaded.Value with{Language=settings.Language,Workspaces=runtime.Workspaces,ActiveTab=runtime.ActiveTab,SftpPanelWidth=runtime.SftpPanelWidth};
        var check=new SettingsDraft(candidate);if(check.Validate(candidate,Workspaces.SelectMany(w=>w.State.Profiles)).Count>0)throw new InvalidDataException("Configuration references active profiles.");
        var previous=settings;try{foreach(var w in Workspaces)w.ApplySettings(candidate);store.AcceptReload(candidate,loaded.Review);settings=candidate;languagePreferences!.RefreshSelection(loaded.Value.Language);RefreshLabels();RefreshProfiles();ApplyChrome();return Capture();}catch{foreach(var w in Workspaces)w.ApplySettings(previous);settings=previous;throw;}
    }
    void ApplyAndSave(AppSettings candidate,SettingsEditReview? review=null)
    {
        var previous = settings;bool languageChanged=candidate.Language!=previous.Language;
        try
        {
            foreach (var workspace in Workspaces) workspace.ApplySettings(candidate);
            if(review!=null)store.SaveReviewed(candidate,review);else if(languageChanged)store.Save(candidate);else store.SaveRuntime(candidate); settings = candidate; if(!store.HasIndependentLanguage){UILanguage.Current = settings.Language;if(languagePreferences==null||languageChanged)languagePreferences=new(store,()=>settings); }
            RefreshLabels(); RefreshProfiles(); ApplyChrome(); paths.Log("settings-saved", new { version = settings.Version });
        }
        catch
        {
            foreach (var workspace in Workspaces) { try { workspace.ApplySettings(previous); } catch (Exception ex) { paths.Log("settings-rollback-failed", new { type = ex.GetType().Name }); } }
            throw;
        }
    }
}
