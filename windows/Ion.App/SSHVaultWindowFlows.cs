using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Windows.Storage.Pickers;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHVaultWindow
{
    void InvalidateRestore(){restorePreview?.Dispose();restorePreview=null;securityReview=null;if(step==1)step=0;reviewed.IsChecked=false;}
    void ClearSecrets(){secret.Password="";newPassword.Password="";confirmation.Password="";}
    void ClearFlow(){ClearSyncFlow();InvalidateRestore();flow=null;step=0;backupPath=null;recoveryKey=null;recoveryText.Text="";ClearSecrets();savedRecovery.IsChecked=false;}
    async Task<bool> ConfirmDiscard()
    {
        if(recoveryKey!=null){Report(L("请先保存并确认恢复密钥。","Save and confirm the recovery key first."));return false;}
        if(!HasDraft)return true;if(presenting||closed)return false;presenting=true;
        try{var dialog=new ContentDialog{XamlRoot=surface.XamlRoot,RequestedTheme=surface.RequestedTheme,Title=L("放弃未完成的操作？","Discard unfinished operation?"),Content=L("将清除本窗口内的输入与预览，不修改已保存的保险库。","Inputs and previews in this window will be cleared. Saved vault data is unchanged."),PrimaryButtonText=L("放弃","Discard"),CloseButtonText=L("继续编辑","Keep editing"),DefaultButton=ContentDialogButton.Close};return await dialog.ShowAsync()==ContentDialogResult.Primary;}
        finally{presenting=false;}
    }
    async Task StartFlow(string kind)
    {
        if(busy||presenting||!await ConfirmDiscard())return;ClearFlow();flow=kind;secret.Header=kind=="recover"?L("恢复密钥","Recovery key"):kind=="restore"?L("该备份的保险库密码","Vault password for this backup"):L("保险库密码","Vault password");recoveryMode.IsChecked=false;SelectSection(FlowSection);Report("");
    }
    async Task CancelFlow(){if(!busy&&await ConfirmDiscard()){ClearFlow();Render();Report(L("操作已取消。","Operation cancelled."));}}
    internal async Task<bool> RequestClose()
    {
        if(closed)return true;if(busy){operation?.Cancel();Report(L("正在取消，请等待操作结束后再关闭。","Cancelling. Wait for the operation to finish before closing."));return false;}
        if(presenting||!await ConfirmDiscard())return false;forceClose=true;window.Close();return true;
    }
    internal void ClosePermanently(){forceClose=true;window.Close();}
    async Task OpenSync(){if(busy||presenting)return;SelectSection(2);await Refresh();}
    bool ValidPassword(){if(newPassword.Password.Length<12){Report(L("新密码至少 12 个字符。","Use at least 12 characters for the new password."));return false;}if(newPassword.Password!=confirmation.Password){Report(L("两次输入的密码不一致。","Passwords do not match."));return false;}return true;}
    FrameworkElement BuildFlow()
    {
        var panel=new StackPanel{Spacing=12};activeFlowPanel=panel;string title=flow switch{"create"=>L("创建保险库","Create vault"),"unlock"=>L("解锁保险库","Unlock vault"),"recover"=>L("使用恢复密钥重设密码","Reset password with recovery key"),"password"=>L("修改保险库密码","Change vault password"),"renew"=>L("重新生成恢复密钥","Generate new recovery key"),_=>L("恢复加密备份","Restore encrypted backup")};panel.Children.Add(new TextBlock{Text=title,FontSize=23,TextWrapping=TextWrapping.Wrap});
        if(recoveryKey!=null)
        {
            panel.Children.Add(Text(L("此恢复密钥只在本次流程中显示。请保存到设备之外；关闭或锁定后无法再次查看，可在安全页重新生成。","This recovery key is shown only during this operation. Save it outside this device. After closing or locking, generate a replacement in Security."),true));Put(panel,recoveryText,savedRecovery);panel.Children.Add(Action(L("已保存，完成","Saved, finish"),()=>{if(savedRecovery.IsChecked!=true){Report(L("请确认已安全保存恢复密钥。","Confirm you saved the recovery key safely."));return Task.CompletedTask;}ClearFlow();Report(L("恢复密钥已确认保存。","Recovery key confirmed saved."));Render();return Task.CompletedTask;},primary:true));
        }
        else if(step==1)
        {
            string summary=flow switch{"create"=>L("将创建本机加密保险库。下一步必须保存恢复密钥。","Creates an encrypted local vault. Save the recovery key in the next step."),"password"=>L("只更新保险库密码，恢复密钥不变。同步启用时，此更改将随下一次同步上传。","Changes only the vault password; the recovery key stays valid. When sync is enabled, this change uploads with the next sync."),"recover"=>L("验证恢复密钥后重设保险库密码并解锁，不删除主机或凭据。","Validates the recovery key, resets the vault password and unlocks, preserving hosts and credentials."),"renew"=>L("原恢复密钥将失效。新密钥必须另行保存，保险库密码不变。","The previous recovery key becomes invalid. Save the new key separately; the vault password is unchanged."),_=>global::Ion.Platform.UILanguage.F($"备份包含 {restorePreview?.Hosts} 台主机、{restorePreview?.Groups} 个分组。将替换本机保险库；已有库保留加密回滚副本。设备密钥需重新绑定，同步关闭，恢复后请检查。",$"Backup contains {restorePreview?.Hosts} hosts and {restorePreview?.Groups} groups. Replaces this device's vault, retaining an encrypted rollback copy of the previous vault. Rebind device keys and review sync settings; sync is disabled after restore.")};panel.Children.Add(Text(summary));if(flow=="restore")panel.Children.Add(Text(SFTPEntry.DisplayText(backupPath??""),true));Put(panel,reviewed);panel.Children.Add(Buttons(Action(L("返回修改","Back"),()=>{InvalidateRestore();Render();return Task.CompletedTask;}),Action(L("确认执行","Confirm"),CommitFlow,primary:true)));
        }
        else
        {
            if(flow=="restore"){panel.Children.Add(Text(backupPath==null?L("选择本机盘上的加密备份，然后验证。","Choose an encrypted backup on a local drive, then validate."):SFTPEntry.DisplayText(backupPath),true));panel.Children.Add(Action(L("选择备份文件…","Choose backup file…"),PickBackup));Put(panel,recoveryMode,secret);}
            else if(flow is "unlock" or "recover")Put(panel,secret);
            if(flow is "create" or "password" or "recover")Put(panel,newPassword,confirmation);
            if(flow=="renew")panel.Children.Add(Text(L("此操作会替换原恢复密钥。","This operation replaces the previous recovery key.")));
            var primary=Action(flow=="unlock"?L("解锁","Unlock"):flow=="restore"?L("验证并预览","Validate and preview"):L("下一步","Next"),ReviewFlow,primary:true);
            if(flow=="unlock"){primary.IsEnabled=secret.Password.Length>0&&!busy&&!presenting;panel.Children.Add(Buttons(primary,Action(L("取消","Cancel"),CancelFlow)));}
            else panel.Children.Add(primary);
        }
        if(recoveryKey==null&&flow!="unlock")panel.Children.Add(Action(L("取消","Cancel"),CancelFlow));foreach(var input in new Control[]{secret,newPassword,confirmation,recoveryMode,reviewed,savedRecovery})input.IsEnabled=!busy&&!presenting;
        var scroll=new ScrollViewer{Content=panel,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(4,2,8,8)};AccessibleUI.Prepare(panel);return scroll;
    }
    async Task ReviewFlow()
    {
        if(flow is "create" or "password" or "recover"&&!ValidPassword())return;
        string kind=flow!,credential=secret.Password;bool useRecovery=recoveryMode.IsChecked==true;string? path=backupPath;
        if(kind=="restore"&&path==null){Report(L("请先选择备份文件。","Choose a backup file first."));return;}
        await Run(async token=>{
            if(kind=="unlock"){await vault.UnlockAsync(credential,token:token);token.ThrowIfCancellationRequested();ClearFlow();}
            else if(kind=="create"){step=1;reviewed.IsChecked=false;}
            else if(kind=="restore"){var bytes=await SSHBackupFile.ReadAsync(path!,token);var preview=await vault.PreviewRestoreAsync(bytes,credential,useRecovery,token);if(token.IsCancellationRequested||closed){preview.Dispose();token.ThrowIfCancellationRequested();return;}InvalidateRestore();restorePreview=preview;step=1;}
            else{var review=await vault.ReviewSecurityAsync(token);token.ThrowIfCancellationRequested();securityReview=review;step=1;reviewed.IsChecked=false;}
        },kind=="unlock"?L("已解锁保险库。","Vault unlocked."):L("请核对影响并明确确认。","Review the effects and confirm explicitly."));
    }
    async Task CommitFlow()
    {
        if(reviewed.IsChecked!=true){Report(L("请先勾选已核对本次操作。","Check that you reviewed this operation."));return;}
        string kind=flow!,password=newPassword.Password,credential=secret.Password;var review=securityReview;var preview=restorePreview;string? path=backupPath;
        // The in-flight operation owns this key until completion; lock clears UI immediately.
        if(kind=="restore")restorePreview=null;
        await Run(async token=>{
            try
            {
                string? generated=null;
                if(kind=="create")generated=await vault.CreateAsync(password,token);
                else if(kind=="password")await vault.ChangePasswordReviewedAsync(review!,password,token);
                else if(kind=="recover")await vault.RecoverPasswordAsync(review!,credential,password,token);
                else if(kind=="renew")generated=await vault.RenewRecoveryAsync(review!,token);
                else{var current=await SSHBackupFile.ReadAsync(path!,token);await vault.RestoreAsync(preview!,current,token);}
                if(token.IsCancellationRequested||closed){if(generated!=null)recoveryLost=true;token.ThrowIfCancellationRequested();return;}
                ClearFlow();if(generated!=null){flow=kind;step=2;recoveryKey=generated;recoveryText.Text=generated;savedRecovery.IsChecked=false;recoveryLost=false;}
            }
            catch{if(kind=="restore"){step=0;reviewed.IsChecked=false;}throw;}
            finally{if(kind=="restore")preview?.Dispose();}
        },L("操作已完成。","Operation completed."));
    }
    async Task PickBackup()
    {
        if(presenting||busy)return;presenting=true;Render();try{var picker=new FileOpenPicker();WinRT.Interop.InitializeWithWindow.Initialize(picker,WinRT.Interop.WindowNative.GetWindowHandle(window));picker.FileTypeFilter.Add("*");var selected=await picker.PickSingleFileAsync();if(!closed&&selected!=null){InvalidateRestore();backupPath=selected.Path;secret.Password="";}}finally{presenting=false;if(!closed)Render();}
    }
    void CheckExportPath(string path){string directory=Path.GetFullPath(Path.Combine(paths.Data,"ssh-vault"))+Path.DirectorySeparatorChar;if(Path.GetFullPath(path).StartsWith(directory,StringComparison.OrdinalIgnoreCase))throw new IOException(L("请选择保险库内部目录之外的位置。","Choose a destination outside the vault's internal directory."));}
    async Task ExportBackup(string? selectedPath=null)
    {
        if(busy||presenting)return;var review=await vault.ReviewSecurityAsync(lifetime.Token);if(selectedPath==null){presenting=true;Render();try{var picker=new FileSavePicker{SuggestedFileName="Ion-vault-"+DateTime.Now.ToString("yyyyMMdd-HHmmss")};picker.FileTypeChoices.Add(L("加密保险库备份","Encrypted vault backup"),new List<string>{".ionvault"});WinRT.Interop.InitializeWithWindow.Initialize(picker,WinRT.Interop.WindowNative.GetWindowHandle(window));var selected=await picker.PickSaveFileAsync();selectedPath=selected?.Path;}finally{presenting=false;if(!closed)Render();}}if(closed||selectedPath==null)return;CheckExportPath(selectedPath);string path=selectedPath;await Run(async token=>{var bytes=await vault.BackupReviewedAsync(review,token);await SSHBackupFile.WriteAsync(path,bytes,true,token);},L("加密备份已导出：","Encrypted backup exported: ")+SFTPEntry.DisplayText(path));
    }
}
