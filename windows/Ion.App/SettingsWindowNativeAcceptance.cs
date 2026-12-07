using Ion.Platform;
using System.Text.Json.Nodes;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Windows.Graphics;
namespace Ion.App;
sealed partial class SettingsWindow
{
    internal async Task<int> CheckNative(Func<Window,string,Task> capture,Func<UILanguagePreferences?> appLanguage)
    {
        int checks=0;void CheckResult(bool ok,string name){if(!ok)throw new Exception(name);checks++;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(15);while(!ready()&&DateTime.UtcNow<until)await Task.Delay(30);if(!ready())throw new Exception("Settings native wait timeout");}
        void Invoke(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        CheckResult(navigation.Items.Count==4&&pages.Count==4&&window.ExtendsContentIntoTitleBar,"four native sections and shared custom caption");
        CheckResult(!draft.IsDirty&&!save.IsEnabled,"clean settings do not offer save");
        Select(1);await Task.Delay(150);await capture(window,"st2-appearance.png");
        fontSize.Text="invalid";await Task.Delay(50);CheckResult(draft.IsDirty&&Check().ContainsKey("fontSize")&&!save.IsEnabled&&fieldErrors["fontSize"].Visibility==Visibility.Visible,"invalid numeric text is inline and disables save");
        fontSize.Value=19;await Task.Delay(50);CheckResult(save.IsEnabled&&draft.Appearance.FontSize==19,"correct numeric input restores save");
        Select(0);Select(1);CheckResult(fontSize.Value==19&&draft.IsDirty,"section navigation retains draft");
        languagePicker.SelectedItem=languagePicker.Items.Cast<App.SettingChoice>().Single(l=>l.Value=="ja");CheckResult(store.Load().Value.Language=="ja"&&store.Load().Value.Appearance.FontSize!=19&&language.RequiresReopen,"independent language save does not submit settings draft");
        Invoke(save);await Wait(()=>!busy&&!draft.IsDirty);await Task.Delay(150);CheckResult(!closed&&status.Text.Contains("saved")&&store.Load().Value.Appearance.FontSize==19&&store.Load().Value.Language=="ja","native save applies, retains language and leaves window open");
        CheckResult(ReferenceEquals(language,appLanguage()),"ordinary save retains independent language service identity");
        languagePicker.SelectedItem=languagePicker.Items.Cast<App.SettingChoice>().Single(l=>l.Value=="en-US");CheckResult(!language.RequiresReopen,"language selector remains usable after settings save");
        Select(2);await Task.Delay(100);shortcutInputs["newTab"].Text=shortcutInputs["split"].Text;await Wait(()=>draft.Shortcuts["newTab"]==shortcutInputs["split"].Text);CheckResult(Check().ContainsKey("shortcut.newTab")&&Check().ContainsKey("shortcut.split")&&!save.IsEnabled,"shortcut conflicts mark both inputs");shortcutInputs["newTab"].Text="Ctrl+Alt+T";await Wait(()=>draft.Shortcuts["newTab"]=="Ctrl+Alt+T");CheckResult(save.IsEnabled,"valid shortcut clears conflict");
        selectedProfile=draft.Profiles.First(p=>p.Id=="powershell").Id;RefreshProfiles();int profileCount=draft.Profiles.Length;RemoveProfile();CheckResult(draft.Profiles.Length==profileCount,"default or active profile cannot be removed");
        AddProfile();string custom=selectedProfile!;CheckResult(draft.Profiles.Length==profileCount+1&&Profile?.Id==custom,"add profile opens selected detail");
        var name=SSHFormPresentation.Find<TextBox>(profileEditor).Single(t=>AutomationProperties.GetAutomationId(t)=="profile."+custom+".name");name.Text="PUBLIC custom shell";await Wait(()=>draft.Profiles.Single(p=>p.Id==custom).Name==name.Text);CheckResult(draft.Profiles.Single(p=>p.Id==custom).Name==name.Text,"profile detail edits model without reparenting inputs");
        EditProfile(p=>p with{Arguments=["PUBLIC space value","","quote\"literal"]});RenderProfile();CheckResult(SSHFormPresentation.Find<TextBox>(profileEditor).Count(t=>AutomationProperties.GetAutomationId(t).StartsWith("profile."+custom+".argument."))==3,"arguments use rows rather than JSON");
        var argument=SSHFormPresentation.Find<TextBox>(profileEditor).Single(t=>AutomationProperties.GetAutomationId(t)=="profile."+custom+".argument.2");argument.Text="PUBLIC \"quote\" & value";await Wait(()=>Profile!.Arguments[2]==argument.Text);CheckResult(Profile!.Arguments[1]==""&&Profile.Arguments[2]==argument.Text,"literal arguments preserve empty values and quotes");
        Invoke(save);await Wait(()=>!busy&&!draft.IsDirty);CheckResult(store.Load().Value.Profiles.Single(p=>p.Id==custom).Arguments.SequenceEqual(new[]{"PUBLIC space value","","PUBLIC \"quote\" & value"}),"profile argument array round trips after native save");
        // Reject a save with an occupied target, then retry the same retained draft.
        Select(1);fontSize.Value=20;string retained=File.ReadAllText(paths.Settings);
        using(var held=new FileStream(paths.Settings,FileMode.Open,FileAccess.Read,FileShare.Read)){CheckResult(!await Save()&&draft.IsDirty&&File.ReadAllText(paths.Settings)==retained&&!closed,"save failure retains draft file and window");}
        CheckResult(await Save()&&!draft.IsDirty&&store.Load().Value.Appearance.FontSize==20,"same native draft retries after IO failure");
        // A live editable change must not disappear through an autosave or draft commit.
        fontSize.Value=21;var external=JsonNode.Parse(File.ReadAllText(paths.Settings))!.AsObject();external["Appearance"]!["FontSize"]=22;File.WriteAllText(paths.Settings,external.ToJsonString());retained=File.ReadAllText(paths.Settings);
        CheckResult(!await Save()&&conflict&&draft.IsDirty&&File.ReadAllText(paths.Settings)==retained,"external edit conflict retains draft and external bytes");
        await DialogAcceptance("PrimaryButton",Reload);CheckResult(!conflict&&!draft.IsDirty&&fontSize.Value==22,"explicit reload resolves conflict and refreshes draft");
        fontSize.Value=23;CheckResult(!await DialogAcceptance("CloseButton",RequestClose)&&!closed&&draft.IsDirty,"keep editing close choice retains draft");
        Select(0);await DialogAcceptance("PrimaryButton",ResetSection);CheckResult(draft.IsDirty&&store.Load().Value.Appearance.FontSize==22&&language.Selection=="en-US","section reset only edits draft and retains independent language");
        // Reset the appearance draft, then validate a normal and compact real layout.
        Select(1);await DialogAcceptance("PrimaryButton",ResetSection);CheckResult(fontSize.Value==16&&draft.Appearance.TerminalThemeId==""&&draft.IsDirty,"appearance reset restores draft defaults without saving");
        await capture(window,"st2-reset-draft.png");
        double scale=surface.XamlRoot.RasterizationScale;window.AppWindow.Resize(new SizeInt32((int)(760*scale),(int)(520*scale)));await Task.Delay(200);CheckResult(compact.Visibility==Visibility.Visible&&navigation.Visibility==Visibility.Collapsed,"minimum window uses compact section selector");
        foreach(int i in new[]{0,1,2,3}){Select(i);await Task.Delay(80);CheckResult(((ScrollViewer)host.Content).ScrollableWidth<1,"section fits horizontal bounds "+i);if(i==2){CheckResult(profileBack.Visibility==Visibility.Visible&&profileOverview.Visibility==Visibility.Collapsed,"compact profiles show selected detail with back action");Invoke(profileBack);CheckResult(profileOverview.Visibility==Visibility.Visible&&profileEditorHost.Visibility==Visibility.Collapsed,"compact profile back returns to overview");profiles.SelectedIndex=0;await Task.Delay(50);}
            await capture(window,"st2-compact-"+i+".png");}
        return checks;
    }
}
public partial class App
{
    async Task SettingsWindowAcceptance()
    {
        int checks=0;void Check(bool value,string name){if(!value)throw new Exception(name);checks++;paths.Log("st2-check",new{name});}
        try
        {
            await Task.Delay(500);ApplyAndSave(Capture() with{Language="en-US"});var original=CurrentWorkspace!.Active;int recreations=original.GraphicsRecreations;
            await ShowSettings();var editor=settingsWindow!;Check(shell.TerminalHost.Visibility==Visibility.Visible&&!dialogOpen,"settings window does not replace or block terminal");await ShowSettings();Check(ReferenceEquals(editor,settingsWindow),"repeated settings command retains single window and draft");
            checks+=await editor.CheckNative(CaptureSyncPreview,()=>languagePreferences);Check(ReferenceEquals(original,CurrentWorkspace!.Active)&&original.GraphicsRecreations==recreations,"settings save and language changes retain terminal and renderer");
            // Main-window close must honour the settings window's keep-editing choice.
            await editor.DialogAcceptance("CloseButton",CloseWindow);Check(ReferenceEquals(editor,settingsWindow)&&!closing,"main close respects settings dirty protection");
            await editor.DiscardAcceptance();Check(settingsWindow==null&&ReferenceEquals(original,CurrentWorkspace!.Active),"discard closes only settings, keeping terminal alive");
            await ShowSettings();editor=settingsWindow!;editor.FontSizeControl.Value=24;Check(await editor.DialogAcceptance("PrimaryButton",editor.RequestClose)&&settingsWindow==null&&store.Load().Value.Appearance.FontSize==24,"save and close persists before closing editor");
            // Read-only versions have no accidental editable controls or writes.
            var futurePaths=new AppPaths(Path.Combine(paths.Data,"future"));File.WriteAllText(futurePaths.Settings,"{\"Version\":99}");var futureStore=new SettingsStore(futurePaths);var future=futureStore.Load();var prefs=new UILanguagePreferences(futureStore,()=>future.Value);
            var readOnlyEditor=new SettingsWindow(window,futureStore,futurePaths,prefs,()=>future.Value,()=>[],(_,_)=>throw new Exception("Read-only commit invoked"),()=>future.Value,true,_=>{},()=>{},()=>{},()=>{});readOnlyEditor.ApplyTheme(root,chromeBrushes);await readOnlyEditor.Show();Check(!readOnlyEditor.FontSizeControl.IsEnabled&&!readOnlyEditor.LanguagePicker.IsEnabled,"future version disables preference inputs");await readOnlyEditor.RequestClose();Check(File.ReadAllText(futurePaths.Settings)=="{\"Version\":99}","future version remains unchanged");
            await CheckU5c();Check(true,"theme preview discard save and live-session regression");
            paths.Log("st2-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){settingsWindow?.ClosePermanently();paths.Log("st2-acceptance",new{passed=false,checks,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
