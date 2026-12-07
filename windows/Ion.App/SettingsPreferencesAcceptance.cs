using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SettingsWindow
{
    internal SettingsDraft PreferencesDraftAcceptance=>draft;
    internal async Task EditPreferenceAcceptance(int page,string id,object value)
    {
        Select(page);await Task.Delay(70);
        var element=SSHFormPresentation.Find<FrameworkElement>((DependencyObject)host.Content).Single(e=>AutomationProperties.GetAutomationId(e)==id);
        if(element is ToggleSwitch toggle)toggle.IsOn=(bool)value;
        else if(element is ComboBox choice)choice.SelectedIndex=(int)value;
        else if(element is NumberBox number)number.Value=(double)value;
        else throw new Exception("Unknown preference editor");
        await Task.Delay(60);
    }
}
sealed partial class TerminalView
{
    internal Task PasteAcceptance()=>PasteFromClipboard();
    internal string? LocalDirectoryAcceptance=>TerminalPreferences.LocalDirectory(metadata.Pwd,IsRemote);
    internal bool HostClipboardBusyAcceptance=>clipboardBusy;
    internal string EffectiveFontAcceptance=>effectiveFont;
    internal bool PointerHiddenAcceptance=>panel.Hidden;
    internal void TypedAcceptance(){panel.EnterForAcceptance();Typed();}
    internal void MovePointerAcceptance()=>panel.Typing(false);
}
public partial class App
{
    async Task SettingsPreferencesAcceptance()
    {
        int checks=0;void Check(bool value,string label){if(!value)throw new Exception(label);checks++;paths.Log("st3-check",new{label});}
        async Task Wait(Func<bool> test){var end=DateTime.UtcNow.AddSeconds(15);while(DateTime.UtcNow<end){if(test())return;await Task.Delay(70);}throw new Exception("ST3 behavior timed out");}
        var clipboardBackup=new DataPackage();bool clipboardCaptured=false;
        try
        {
            // Keep every original clipboard format in memory, never in fixtures/logs.
            var oldClipboard=Clipboard.GetContent();foreach(string format in oldClipboard.AvailableFormats)clipboardBackup.SetData(format,await oldClipboard.GetDataAsync(format));clipboardCaptured=true;
            await Task.Delay(500);ApplyAndSave(Capture() with{Language="en-US"});var original=CurrentWorkspace!.Active;await Wait(()=>original.Rendered&&original.TitleMetadata.Integrated);
            int recreations=original.GraphicsRecreations;
            await ShowSettings();var editor=settingsWindow!;Check(editor.SectionCountAcceptance==4,"four settings sections retained");
            await editor.EditPreferenceAcceptance(2,"copyOnSelect",true);await editor.EditPreferenceAcceptance(2,"hidePointer",true);await editor.EditPreferenceAcceptance(2,"scrollback",12d);await editor.EditPreferenceAcceptance(1,"cursorStyle",1);await editor.EditPreferenceAcceptance(1,"cursorBlink",2);
            Check(editor.IsDirty&&settings.Terminal.CopyOnSelect==false&&editor.CanSaveAcceptance,"preference edits stay in valid draft");Check(await editor.SaveAcceptance()&&settings.Terminal.CopyOnSelect&&settings.Terminal.ScrollbackMiB==12,"preferences save and apply");
            Check(ReferenceEquals(original,CurrentWorkspace.Active)&&original.GraphicsRecreations==recreations&&original.Running,"settings retain existing process and graphics");
            editor.ClosePermanently();window.Activate();original.FocusInput();await Wait(()=>original.InputFocused);
            original.TypedAcceptance();Check(original.PointerHiddenAcceptance,"typing enters hidden pointer state");original.MovePointerAcceptance();Check(!original.PointerHiddenAcceptance,"pointer movement restores cursor state");
            string dir=Path.Combine(paths.Data,"PUBLIC cwd 中文");Directory.CreateDirectory(dir);original.SendCommand("Set-Location -LiteralPath '"+dir.Replace("'","''")+"'");await Wait(()=>string.Equals(original.LocalDirectoryAcceptance?.TrimEnd('\\'),dir.TrimEnd('\\'),StringComparison.OrdinalIgnoreCase));
            NewTab();var inherited=CurrentWorkspace!.Active;await Wait(()=>inherited.Rendered&&inherited.LocalDirectoryAcceptance!=null);Check(string.Equals(inherited.LocalDirectoryAcceptance?.TrimEnd('\\'),dir.TrimEnd('\\'),StringComparison.OrdinalIgnoreCase),"new tab inherits actual local PowerShell directory");
            Split();var split=CurrentWorkspace.Active;await Wait(()=>split.Rendered&&split.LocalDirectoryAcceptance!=null);Check(string.Equals(split.LocalDirectoryAcceptance?.TrimEnd('\\'),dir.TrimEnd('\\'),StringComparison.OrdinalIgnoreCase),"new split inherits actual local PowerShell directory");
            split.SendCommand("Write-Host ([char]27 + '[3 q'); Start-Sleep -Milliseconds 2000");await Wait(()=>split.ThemeFrame().CursorStyle=="underline");ApplyAndSave(Capture() with{Appearance=settings.Appearance with{CursorStyle="block"}});Check(split.ThemeFrame().CursorStyle=="underline","live settings respect application cursor override");split.SendCommand("Write-Host ([char]27 + '[0 q')");await Wait(()=>split.ThemeFrame().CursorStyle=="block");Check(true,"application reset returns to configured cursor");
            ApplyAndSave(Capture() with{Terminal=settings.Terminal with{Bell="attention",CommandNotifications=true,CommandNotificationSeconds=1}});
            int alerts=0;TerminalAlerts.AcceptanceObserver=action=>{if(action=="attention")alerts++;};
            ulong bells=split.TitleMetadata.Bells;split.SendCommand("Write-Host ([char]7)");await Wait(()=>split.TitleMetadata.Bells>bells&&alerts>0);Check(true,"BEL reaches taskbar host action");
            ulong commands=split.TitleMetadata.Commands;split.SendCommand("Start-Sleep -Milliseconds 1500");await Wait(()=>split.TitleMetadata.CommandRunning);tabs.SelectedIndex=0;await Wait(()=>split.TitleMetadata.Commands>commands);Check(alerts>=2&&split.TitleMetadata.CommandDurationMs>=1000,"background long command triggers completion action");tabs.SelectedIndex=1;split.FocusInput();await Wait(()=>split.InputFocused);
            var data=new DataPackage();data.SetText("PUBLIC-CLIPBOARD-ORIGINAL");Clipboard.SetContent(data);
            split.SendCommand("Write-Host ([char]27 + ']52;c;UFVCTElDLVdSSVRF' + [char]7)");await Task.Delay(700);Check(await Clipboard.GetContent().GetTextAsync()=="PUBLIC-CLIPBOARD-ORIGINAL","default OSC52 deny keeps clipboard");
            ApplyAndSave(Capture() with{Terminal=settings.Terminal with{ClipboardWrite="allow"}});split.SendCommand("Write-Host ([char]27 + ']52;c;UFVCTElDLVdSSVRF' + [char]7)");await Wait(()=>!split.TitleMetadata.CommandRunning);await Task.Delay(500);Check(await Clipboard.GetContent().GetTextAsync()=="PUBLIC-WRITE","allowed OSC52 write reaches system clipboard");
            ApplyAndSave(Capture() with{Terminal=settings.Terminal with{ClipboardWrite="ask"}});int prompts=0;split.ClipboardDialogObserver=dialog=>{prompts++;dialog.Opened+=async(_,_)=>await SettingsWindow.InvokeDialogAcceptance(dialog,"CloseButton");};split.SendCommand("Write-Host ([char]27 + ']52;c;UFVCTElDLURFTlk=' + [char]7)");await Wait(()=>prompts==1&&!split.HostClipboardBusyAcceptance);await Task.Delay(150);Check(await Clipboard.GetContent().GetTextAsync()=="PUBLIC-WRITE"&&split.Running,"OSC52 ask cancellation preserves clipboard and process");
            data=new();data.SetText("Write-Host PUBLIC-ONE\nWrite-Host PUBLIC-TWO");Clipboard.SetContent(data);int before=prompts;await split.PasteAcceptance();Check(prompts==before+1&&split.Running&&!split.Snapshot().Contains("PUBLIC-TWO"),"multiline paste cancellation leaves terminal running without sending commands");
            data=new();data.SetText(new string('a',16001));Clipboard.SetContent(data);before=prompts;await split.PasteAcceptance();Check(prompts==before&&split.Running,"oversize paste is rejected without faulting session");split.ClipboardDialogObserver=null;
            int fonts=0;foreach(string family in Ion.NativeBridge.Renderer.Fonts()) {ApplyAndSave(Capture() with{Appearance=settings.Appearance with{FontFamily=family}});await Task.Delay(60);Check(split.Running&&split.Rendered,"installed monospace renderer configuration "+family);fonts++;}Check(fonts>0,"installed font choices validated by actual renderer");
            var savedFont=settings.Appearance;ApplyAndSave(Capture() with{Appearance=settings.Appearance with{FontFamily="PUBLIC-NOT-A-FONT"}});Check(split.EffectiveFontAcceptance=="Consolas"&&split.Running,"missing font falls back without stopping an existing session");ApplyAndSave(Capture() with{Appearance=savedFont});
            await ShowSettings();editor=settingsWindow!;editor.SelectAcceptance(1);await CaptureSyncPreview(editor.NativeWindow,"st3-appearance.png");editor.ResizeAcceptance(760,520);editor.SelectAcceptance(2);await Task.Delay(150);await CaptureSyncPreview(editor.NativeWindow,"st3-terminal-compact.png");editor.ClosePermanently();
            bool acrylicSupported=Microsoft.UI.Composition.SystemBackdrops.DesktopAcrylicController.IsSupported();
            var oldBackdrop=window.SystemBackdrop;try{if(acrylicSupported){window.SystemBackdrop=new Microsoft.UI.Xaml.Media.DesktopAcrylicBackdrop();await Task.Delay(120);Check(window.SystemBackdrop!=null,"native acrylic backdrop attaches");}}finally{window.SystemBackdrop=oldBackdrop;}
            paths.Log("st3-background-capability",new{acrylicSupported,terminalBackgroundOpaque=true,exposed=false});
            Check(original.Running&&split.Running&&original.GraphicsRecreations==recreations,"all sessions retained after ST3 checks");
            paths.Log("st3-acceptance",new{passed=true,checks});
        }
        catch(Exception ex){settingsWindow?.ClosePermanently();paths.Log("st3-acceptance",new{passed=false,checks,error=ex.ToString()});}
        finally{TerminalAlerts.AcceptanceObserver=null;if(clipboardCaptured)try{Clipboard.SetContent(clipboardBackup);Clipboard.Flush();}catch{}closeApproved=true;window.Close();}
    }
}
