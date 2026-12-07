using Ion.Platform;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml;
namespace Ion.App;

public partial class App
{
    Func<ComboBox,TextBlock,NumberBox,Task>? settingsLanguageObserver;
    async Task SettingsLanguageAcceptance(bool reopen)
    {
        int checks=0;void Check(bool value,string label){if(!value)throw new Exception(label);checks++;paths.Log("st1-check",new{label});}
        const string marker="ST1-public-fixture.marker";
        try
        {
            await Task.Delay(500);
            if(reopen)
            {
                Check(File.Exists(Path.Combine(paths.Data,marker)),"reopen uses owned public fixture only");
                Check(settings.Language=="ja"&&UILanguage.Current=="ja"&&languagePreferences?.RunningLanguage=="ja"&&languagePreferences.RequiresReopen==false,"real new process uses saved Japanese preference");
                Check(UILanguage.Text("language.label")=="言語","new process resolves embedded Japanese resource");
            }
            else
            {
                ApplyAndSave(Capture() with{Language="en-US"});File.WriteAllText(Path.Combine(paths.Data,marker),"PUBLIC ST1 FIXTURE");
                var original=CurrentWorkspace!.Active;double sizeBefore=settings.Appearance.FontSize;
                settingsLanguageObserver=async(language,status,size)=>
                {
                    Check(language.Items.Count==11,"native selector exposes ten languages plus system");size.Value=sizeBefore+3;
                    void Choose(string id)=>language.SelectedItem=language.Items.Cast<SettingChoice>().Single(l=>l.Value==id);
                    Choose("ja");await Task.Delay(100);
                    Check(store.Load().Value.Language=="ja"&&store.Load().Value.Appearance.FontSize==sizeBefore,"native language change saves only language, not font draft");
                    Check(UILanguage.Current=="en-US"&&languagePreferences!.RequiresReopen&&status.Text.Contains("日本語"),"native pending status retains current UI language");
                    string retained=File.ReadAllText(paths.Settings);
                    using(var held=new FileStream(paths.Settings,FileMode.Open,FileAccess.Read,FileShare.Read))
                    {
                        Choose("fr");Check(((SettingChoice)language.SelectedItem).Value=="ja"&&status.Text==UILanguage.Text("language.failed")&&File.ReadAllText(paths.Settings)==retained,"native save failure rolls selection back and preserves disk");
                    }
                    Choose("fr");Check(store.Load().Value.Language=="fr","native language selection retries successfully after IO failure");Choose("ja");
                    Check(ReferenceEquals(original,CurrentWorkspace!.Active),"language choice preserves live terminal object");
                    await settingsWindow!.DiscardAcceptance();
                };
                await ShowSettings();store.Save(Capture());Check(store.Load().Value.Language=="ja"&&settings.Appearance.FontSize==sizeBefore,"leaving settings and autosave do not undo language or apply discarded draft");
                settingsLanguageObserver=async(language,status,size)=>
                {
                    Check(((SettingChoice)language.SelectedItem).Value=="ja"&&status.Text.Contains("日本語"),"reopening settings retains saved target and pending state");
                    language.SelectedItem=language.Items.Cast<SettingChoice>().Single(l=>l.Value=="en-US");Check(!languagePreferences!.RequiresReopen,"returning to current language clears native pending state");
                    language.SelectedItem=language.Items.Cast<SettingChoice>().Single(l=>l.Value=="system");Check(store.Load().Value.Language=="system"&&UILanguage.Current=="en-US","system preference saves without changing running interface");
                    language.SelectedItem=language.Items.Cast<SettingChoice>().Single(l=>l.Value=="ja");await Task.Delay(50);await settingsWindow!.DiscardAcceptance();
                };
                await ShowSettings();Check(ReferenceEquals(original,CurrentWorkspace!.Active)&&store.Load().Value.Language=="ja","second settings close preserves terminal and final language");
            }
            settingsLanguageObserver=null;paths.Log("st1-acceptance",new{passed=true,checks,reopen});closeApproved=true;window.Close();
        }
        catch(Exception ex){settingsLanguageObserver=null;settingsWindow?.ClosePermanently();paths.Log("st1-acceptance",new{passed=false,checks,reopen,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
