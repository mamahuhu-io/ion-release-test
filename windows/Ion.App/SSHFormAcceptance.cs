using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Windows.Foundation;
namespace Ion.App;

// Runs only against an explicit fresh acceptance vault. Tests the native dialog's
// configured default action; physical Enter acceptance is separate from this check.
static class SSHFormKeyboard
{
    internal static async Task SubmitDefault(Window window,PasswordBox password,ContentDialog? dialog=null,Button? action=null)
    {
        window.Activate();password.Focus(FocusState.Keyboard);await Task.Delay(100);
        if(dialog!=null)
        {
            if(dialog.DefaultButton!=ContentDialogButton.Primary)throw new Exception("Password default action is not Unlock");
            action=SSHFormPresentation.Find<Button>(dialog).Single(b=>b.Name=="PrimaryButton");
        }
        if(action?.IsEnabled!=true)throw new Exception("Unlock action disabled for nonempty password");
        ((IInvokeProvider)new ButtonAutomationPeer(action).GetPattern(PatternInterface.Invoke)).Invoke();
    }
    internal static void CheckFrame(ContentDialog dialog)
    {
        var frame=SSHFormPresentation.Find<Border>(dialog).Single(b=>b.Name=="BackgroundElement");
        var origin=frame.TransformToVisual(dialog.XamlRoot.Content).TransformPoint(new Point());
        if(origin.Y<48||origin.Y+frame.ActualHeight>dialog.XamlRoot.Size.Height-8||frame.ActualWidth>dialog.XamlRoot.Size.Width-16)throw new Exception("Dialog frame overlaps native caption or window bounds");
        if(dialog.Background is not SolidColorBrush bg||dialog.Resources["ApplicationPageBackgroundThemeBrush"] is not SolidColorBrush expected||bg.Color!=expected.Color)throw new Exception("Dialog does not use terminal palette");
    }
}
sealed partial class SSHConnectionsPage
{
    internal async Task<int> CheckUnlockForm(string password,Func<UIElement,string,Task> capture)
    {
        int checks=0;Exception? failure=null;
        DialogObserver=d=>d.Opened+=async(_,_)=>
        {
            try
            {
                await Task.Delay(200);SSHFormKeyboard.CheckFrame(d);checks++;
                if(d.DefaultButton!=ContentDialogButton.Primary||d.IsPrimaryButtonEnabled)throw new Exception("Unlock default or empty password state");checks++;
                unlock.Password="wrong";await SSHFormKeyboard.SubmitDefault(native!,unlock,d);
                var until=DateTime.UtcNow.AddSeconds(20);while(!SSHFormPresentation.Find<TextBlock>(d).Any(t=>t.Text.Contains("Unlock failed"))&&DateTime.UtcNow<until)await Task.Delay(40);
                if(vault.IsUnlocked||!SSHFormPresentation.Find<TextBlock>(d).Any(t=>t.Text.Contains("Unlock failed")))throw new Exception("Wrong password did not remain in unlock dialog");checks++;
                unlock.Password=password;await capture(d,"manager-unlock.png");await SSHFormKeyboard.SubmitDefault(native!,unlock,d);
            }
            catch(Exception ex){failure=ex;d.Hide();}
        };
        try{await UnlockVault();if(failure!=null)throw failure;if(!vault.IsUnlocked||unlock.Password.Length!=0)throw new Exception("Default action failed to unlock manager vault");checks++;if(!newButton.IsEnabled)throw new Exception("Host actions remain disabled after unlock");checks++;return checks;}
        finally{DialogObserver=null;}
    }
}
sealed partial class SSHVaultWindow
{
    internal async Task<int> CheckUnlockLayout(string password,Func<Window,string,Task> capture)
    {
        await StartFlow("unlock");await Task.Delay(200);
        var buttons=SSHFormPresentation.Find<Button>(activeFlowPanel!).Where(b=>b.Content as string is "Unlock" or "Cancel").ToArray();
        if(buttons.Length!=2||!ReferenceEquals(buttons[0].Parent,buttons[1].Parent))throw new Exception("Unlock actions do not share one row");
        secret.Password=password;await Task.Delay(100);
        var a=buttons[0].TransformToVisual(surface).TransformPoint(new Point());var b=buttons[1].TransformToVisual(surface).TransformPoint(new Point());
        if(Math.Abs(a.Y-b.Y)>1)throw new Exception("Unlock actions stacked at default size");
        await capture(window,"vault-unlock-row.png");await SSHFormKeyboard.SubmitDefault(window,secret,action:buttons.Single(b=>b.Content as string=="Unlock"));
        var until=DateTime.UtcNow.AddSeconds(20);while((!vault.IsUnlocked||flow!=null||busy)&&DateTime.UtcNow<until)await Task.Delay(40);
        if(!vault.IsUnlocked||flow!=null||secret.Password.Length>0)throw new Exception("Inline password Default action failed");return 3;
    }
}
public partial class App
{
    async Task SSHFormAcceptance()
    {
        int checks=0;Exception? failure=null;const string password="PUBLIC-FORM-UNLOCK";
        try
        {
            await Task.Delay(500);ApplyAndSave(Capture() with{Language="en-US"});UILanguage.Current="en-US";EnsureVault();await vault!.CreateAsync(password);
            await ShowSSH();var manager=sshManager!;
            checks+=await manager.CheckHostEditor(async(element,name)=>{SSHFormKeyboard.CheckFrame((ContentDialog)element);checks++;await CaptureSSHExperience(element,name);});
            await vault.LockAsync();await Task.Delay(150);checks+=await manager.CheckUnlockForm(password,CaptureSSHExperience);manager.CloseWindow(true);
            foreach(bool light in new[]{true,false})
            {
                var theme=TerminalThemes.All.First(t=>t.IsLight==light);ApplyAndSave(Capture() with{Appearance=settings.Appearance with{Theme="terminal",TerminalThemeId=theme.Id}});await vault.LockAsync();await Task.Delay(100);
                bridgeDialogObserver=(dialog,kind)=>dialog.Opened+=async(_,_)=>
                {
                    try{await Task.Delay(200);SSHFormKeyboard.CheckFrame(dialog);checks++;if(dialog.DefaultButton!=ContentDialogButton.Primary||dialog.IsPrimaryButtonEnabled||dialog.SecondaryButtonText.Length==0)throw new Exception("Bridge unlock defaults");checks++;var input=SSHFormPresentation.Find<PasswordBox>(dialog).First();input.Password=password;await CaptureSSHExperience(dialog,"bridge-unlock-"+light+".png");await SSHFormKeyboard.SubmitDefault(window,input,dialog);}catch(Exception ex){failure=ex;dialog.Hide();}
                };
                if(!await UnlockBridgeVault("A3",CancellationToken.None,true)||!vault.IsUnlocked)throw new Exception("Bridge default action did not unlock");if(failure!=null)throw failure;checks++;
            }
            bridgeDialogObserver=null;await vault.LockAsync();await Task.Delay(100);await OpenVault(0);checks+=await vaultWindow!.CheckUnlockLayout(password,CaptureSyncPreview);vaultWindow.ClosePermanently();
            paths.Log("ssh-form-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){bridgeDialogObserver=null;sshManager?.CloseWindow(true);vaultWindow?.ClosePermanently();paths.Log("ssh-form-acceptance",new{passed=false,checks,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
