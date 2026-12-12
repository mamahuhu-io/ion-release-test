using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Ion.Platform.UILanguage;
namespace Ion.App;
sealed partial class SSHVaultWindow
{
    internal async Task<int> CheckNative(Func<Window,string,Task> capture, Func<Task> closeLastTab)
    {
        int checks=0;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;paths.Log("sv3-check",new{name});}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(20);while(!ready()&&DateTime.UtcNow<until)await Task.Delay(30);if(!ready())throw new Exception("SV3 condition timeout");}
        await Wait(()=>navigation.IsLoaded);Check(window.ExtendsContentIntoTitleBar,"vault uses common custom caption");Check(navigation.Items.Count==4,"four vault sections");
        await StartFlow("create");newPassword.Password="short";confirmation.Password="short";await ReviewFlow();Check(step==0&&!vault.Exists,"short password rejected");newPassword.Password="PUBLIC-SV3-NATIVE";confirmation.Password="mismatch";await ReviewFlow();Check(step==0&&!vault.Exists,"mismatch rejected");confirmation.Password=newPassword.Password;await ReviewFlow();Check(step==1&&!vault.Exists,"create waits for review");await CommitFlow();Check(!vault.Exists,"create requires explicit checkbox");reviewed.IsChecked=true;await CommitFlow();Check(vault.IsUnlocked&&recoveryKey?.Length==64,"create returns recovery key");Check(BlocksAppClose&&recoveryText.Text==recoveryKey,"unsaved key blocks close");await closeLastTab();Check(!closed&&recoveryKey!=null&&vault.IsUnlocked,"last tab cannot bypass recovery-key close protection");string oldRecovery=recoveryKey!;SelectSection(3);Check(section==0,"cannot leave unsaved key");savedRecovery.IsChecked=true;ClearFlow();Report("");await Refresh();Check(!BlocksAppClose&&recoveryText.Text.Length==0,"confirmed key removed from view");
        foreach(int part in new[]{0,1,2,3}){SelectSection(part);Check(section==part&&host.Content!=null,"section renders "+part);await capture(window,"sv3-section-"+part+".png");}
        await StartFlow("password");newPassword.Password="PUBLIC-SV3-CHANGED";confirmation.Password=newPassword.Password;await ReviewFlow();SelectSection(0);Check(flow=="password"&&step==1&&HasDraft,"navigation preserves reviewed draft");SelectSection(1);await vault.EditAsync(d=>d.AddGroup("PUBLIC changed"));reviewed.IsChecked=true;await CommitFlow();Check(flow=="password"&&notice.Text.Contains("changed"),"stale security review refused");step=0;await ReviewFlow();reviewed.IsChecked=true;await CommitFlow();Check(flow==null,"password flow completes");
        string backup=Path.Combine(paths.Data,"PUBLIC-backup.ionvault");SelectSection(3);await ExportBackup(backup);Check(File.Exists(backup),"native export workflow writes backup");byte[] saved=File.ReadAllBytes(backup);
        await StartFlow("restore");backupPath=backup;secret.Password="wrong";await ReviewFlow();Check(step==0&&secret.Password=="wrong","wrong backup secret retains input");secret.Password="PUBLIC-SV3-CHANGED";await ReviewFlow();Check(step==1&&restorePreview!=null,"backup validated before confirmation");SelectSection(0);Check(restorePreview!=null&&BlocksAutomaticSync,"review survives section switch and blocks background sync");SelectSection(3);File.WriteAllText(backup,"changed");reviewed.IsChecked=true;await CommitFlow();Check(step==0&&restorePreview==null,"changed source rejects restore and clears preview");File.WriteAllBytes(backup,saved);await ReviewFlow();reviewed.IsChecked=true;await CommitFlow();Check(flow==null&&vault.IsUnlocked,"restore completes and unlocks");
        await StartFlow("password");newPassword.Password="PUBLIC-SHOULD-CLEAR";await vault.LockAsync();await Wait(()=>flow==null);Check(secret.Password.Length==0&&newPassword.Password.Length==0&&confirmation.Password.Length==0,"locking clears sensitive inputs");Check(!vault.IsUnlocked&&catalog==null,"locked page clears catalog");await StartFlow("unlock");secret.Password="wrong";await ReviewFlow();Check(!vault.IsUnlocked&&secret.Password=="wrong","failed unlock retains input");secret.Password="PUBLIC-SV3-CHANGED";await ReviewFlow();Check(vault.IsUnlocked&&flow==null&&secret.Password.Length==0,"successful unlock clears password");
        await vault.LockAsync();await Wait(()=>catalog==null);await StartFlow("recover");secret.Password=oldRecovery;newPassword.Password="PUBLIC-SV3-RECOVERED";confirmation.Password=newPassword.Password;await ReviewFlow();Check(step==1&&!vault.IsUnlocked,"recovery reset reviewed while locked");reviewed.IsChecked=true;await CommitFlow();Check(vault.IsUnlocked&&flow==null,"recovery reset completes");await StartFlow("renew");await ReviewFlow();reviewed.IsChecked=true;await CommitFlow();Check(recoveryKey!=null&&recoveryKey!=oldRecovery,"native recovery rotation displays replacement");await vault.LockAsync();await Wait(()=>flow==null);Check(recoveryText.Text.Length==0&&recoveryLost,"lock clears unconfirmed recovery key and explains replacement");await StartFlow("unlock");secret.Password="PUBLIC-SV3-RECOVERED";await ReviewFlow();SelectSection(1);Check(vault.IsUnlocked&&recoveryLost,"password remains usable after interrupted key display");await capture(window,"sv3-security-final.png");
        return checks;
    }
}
public partial class App
{
    async Task SSHVaultAcceptance()
    {
        int checks=0;try
        {
            await Task.Delay(400);UILanguage.Current="en-US";await OpenVault(0);var page=vaultWindow!;checks+=await page.CheckNative(CaptureSyncPreview, () => CloseTab((TabViewItem)tabs.SelectedItem));var original=settings;
            foreach(bool light in new[]{true,false}){var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});if(((FrameworkElement)page.NativeWindow.Content).RequestedTheme!=(light?ElementTheme.Light:ElementTheme.Dark))throw new Exception("Vault theme propagation");checks++;}ApplyAndSave(original);
            page.ClosePermanently();if(vaultWindow!=null)throw new Exception("Vault window lifecycle");checks++;paths.Log("sv3-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("sv3-acceptance",new{passed=false,checks,error=ex.ToString()});vaultWindow?.ClosePermanently();closeApproved=true;window.Close();}
    }
}
