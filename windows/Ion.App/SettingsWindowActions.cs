using System.Diagnostics;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SettingsWindow
{
    async Task<ContentDialogResult> Confirm(string title,string description,string primary,string secondary="",bool primaryEnabled=true)
    {
        var dialog=new ContentDialog{XamlRoot=surface.XamlRoot,RequestedTheme=surface.RequestedTheme,Title=title,Content=new StackPanel{Tag="settings-confirm",Children={Text(description)}},PrimaryButtonText=primary,SecondaryButtonText=secondary,CloseButtonText=L("继续编辑","Keep editing"),DefaultButton=ContentDialogButton.Close,IsPrimaryButtonEnabled=primaryEnabled};
        var dismissed=new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);dialog.Closed+=(_,_)=>dismissed.TrySetResult();
        DialogObserver?.Invoke(dialog);
        try{var result=await AccessibleUI.ShowAsync(dialog);await dismissed.Task;return result;}
        catch{Report(L("无法显示确认窗口，草稿已保留，请重试。","Could not show confirmation. The draft is retained; retry."));return ContentDialogResult.None;}
    }
    internal async Task<bool> RequestClose()
    {
        if(closed)return true;if(busy||presenting){Report(L("请完成当前操作后关闭。","Finish the current operation before closing."));return false;}
        if(!draft.IsDirty){ClosePermanently();return true;}
        window.Activate();var errors=Check();presenting=true;Check();ContentDialogResult choice;
        try{choice=await Confirm(L("保存设置修改？","Save settings changes?"),L("语言偏好已单独保存。可保存其他修改、放弃草稿，或继续编辑；不会结束终端会话。","Language preferences are saved separately. Save other changes, discard the draft, or keep editing. Terminal sessions will stay open."),L("保存并关闭","Save and close"),L("放弃修改","Discard changes"),errors.Count==0&&!readOnly&&!conflict);}
        finally{presenting=false;Check();}
        if(choice==ContentDialogResult.Secondary){ClosePermanently();return true;}
        if(choice==ContentDialogResult.Primary&&await Save()){ClosePermanently();return true;}return false;
    }
    async Task<bool> Save()
    {
        if(readOnly||busy||presenting||conflict||!draft.IsDirty)return false;
        if(Check().Count>0)return false;
        busy=true;Check();Report(L("正在保存…","Saving…"));await Task.Yield();
        string result;bool success=false;
        try
        {
            var current=live();if(draft.Validate(current,usedProfiles()).Count>0)throw new InvalidDataException("Invalid draft");
            baseline=commit(draft,review??throw new SettingsChangedException());draft=new(baseline);ResetBaselines();
            review=store.ReviewEdit(baseline);success=true;result=L("设置已保存并应用。Shell 程序、参数和启动目录在新会话生效。","Settings saved and applied. Shell programs, arguments and directories apply to new sessions.");
        }
        catch(SettingsChangedException){conflict=true;result=L("配置已在其他位置修改。草稿已保留，请重新载入后再编辑，避免覆盖外部修改。","Settings changed elsewhere. Your draft is retained. Reload before editing to avoid overwriting external changes.");}
        catch{result=L("无法保存设置，草稿已保留。请检查文件是否可写及字段内容后重试。","Could not save settings. Your draft is retained. Check file access and field values, then retry.");}
        finally{busy=false;Check();}
        if(success){SyncControls();cleanFeedback=result;Check();}Report(result);return success;
    }
    async Task ResetSection()
    {
        if(readOnly||busy||presenting)return;presenting=true;Check();ContentDialogResult choice;
        try{choice=await Confirm(L("重置此分区？","Reset this section?"),section switch{0=>L("重置启动恢复、自动检查更新、通知与关闭选项，不改变语言偏好。保存后生效。","Resets startup restore, automatic update checks, notification and closing preferences. Language preferences are unchanged. Save to apply."),1=>L("重置主题、字体、字号与光标草稿，不立即改变现有会话。保存后生效。","Resets draft theme, font, size and cursor. Existing sessions are unchanged until saving."),_=>L("恢复终端行为、默认快捷键和默认 Shell 选择，不删除 Shell 配置、主机或保险库。保存后生效。","Restores terminal behavior, shortcuts and default shell selection without deleting profiles, hosts or vaults. Save to apply.")},L("重置草稿","Reset draft"));}
        finally{presenting=false;Check();}
        if(choice!=ContentDialogResult.Primary)return;
        if(section==0){draft.RestoreWorkspace=true;draft.AutomaticallyCheckForUpdates=true;draft.Terminal=draft.Terminal with{CommandNotifications=false,CommandNotificationSeconds=10,CommandNotificationAction="attention",Bell="off",ConfirmClose="always"};}
        else if(section==1)draft.Appearance=new();
        else if(section==2){var general=draft.Terminal;draft.Terminal=new TerminalPreferences{CommandNotifications=general.CommandNotifications,CommandNotificationSeconds=general.CommandNotificationSeconds,CommandNotificationAction=general.CommandNotificationAction,Bell=general.Bell,ConfirmClose=general.ConfirmClose};draft.Shortcuts=new(new AppSettings().Shortcuts);draft.DefaultProfile=draft.Profiles.Any(p=>p.Id=="powershell")?"powershell":draft.Profiles[0].Id;}
        SyncControls();Check();
    }
    async Task Reload()
    {
        if(busy||presenting)return;
        if(draft.IsDirty)
        {
            presenting=true;Check();ContentDialogResult choice;
            try{choice=await Confirm(L("重新载入设置？","Reload settings?"),L("放弃未保存的设置草稿，读取磁盘配置；已保存语言和运行中的会话保留。","Discards the unsaved draft and reads settings from disk. Saved language and running sessions are retained."),L("放弃并重新载入","Discard and reload"));}finally{presenting=false;Check();}
            if(choice!=ContentDialogResult.Primary)return;
        }
        try{baseline=reloadSettings();draft=new(baseline);review=readOnly?null:store.ReviewEdit(baseline);conflict=false;ResetBaselines();SyncControls();cleanFeedback=L("已重新载入设置。","Settings reloaded.");Check();Report(cleanFeedback);}
        catch{Report(L("无法安全重新载入配置。草稿已保留，请检查文件版本、内容及当前会话引用。","Could not safely reload settings. Your draft is retained. Check the file version, contents and active session references."));}
    }
    void SyncControls()
    {
        binding=true;foreach(var update in preferenceBindings)update();restore.IsChecked=draft.RestoreWorkspace;automaticUpdates.IsChecked=draft.AutomaticallyCheckForUpdates;font.SelectedItem=draft.Appearance.FontFamily;fontSize.Value=draft.Appearance.FontSize;theme.ApplyDraft(draft.Appearance);
        foreach(var (id,input) in shortcutInputs)input.Text=draft.Shortcuts[id];RefreshProfiles();languagePicker.SelectedItem=languagePicker.Items.Cast<App.SettingChoice>().Single(l=>l.Value==language.Selection);LanguageState();binding=false;
    }
    void OpenPath(string path)
    {
        try{if(!File.Exists(path)&&!Directory.Exists(path))throw new FileNotFoundException();Process.Start(new ProcessStartInfo(path){UseShellExecute=true});}
        catch{Report(L("无法打开该位置，请检查路径是否存在及系统文件关联。","Could not open this location. Check the path and system file associations."));}
    }
    void BuildAdvanced(StackPanel page)
    {
        var files=Group(page,L("配置文件与本机数据","Configuration and local data"));
        files.Children.Add(new StackPanel{Spacing=8,Padding=new Thickness(0,12,0,12),Children={Text(paths.Settings,true),Buttons(Button(L("打开配置文件","Open settings file"),()=>OpenPath(paths.Settings)),Button(L("打开数据目录","Open data folder"),()=>OpenPath(paths.Data)))}});
        files.Children.Add(Buttons(Button(L("导出有效偏好…","Export effective preferences…"),async()=>await ExportPreferences())));
        var diagnostics=Group(page,L("诊断","Diagnostics"));diagnostics.Children.Add(Buttons(Button(L("检查磁盘配置","Check on-disk settings"),CheckDiskSettings)));diagnostics.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Text(readOnly?L("此配置版本不可写。原文件已保留，请使用兼容版本。","This settings version is read-only. The original file is retained; use a compatible version."):L("字段错误会在对应位置标注。外部修改时需重新载入，保存失败会保留草稿。","Field errors appear beside their controls. External changes require reload; failed saves retain the draft."),true)});
        var related=Group(page,L("相关管理","Related management"));related.Children.Add(new Border{Padding=new Thickness(0,12,0,12),Child=Buttons(Button(L("打开 SSH 主机管理","Open SSH host manager"),openSSH),Button(L("打开保险库","Open vault"),openVault))});
    }
}
