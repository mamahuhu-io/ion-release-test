using System.Security.Cryptography;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

public partial class App
{
    // Only called from the existing explicit fresh-data acceptance mode.
    async Task SSHExternalAcceptance(TerminalView pane,string fingerprint,string keyPath,string hostPublic)
    {
        int checks=0,credentials=0,sequence=0;bool cancelCredential=false;Exception? dialogFailure=null;
        void Check(bool condition,string label){if(!condition)throw new Exception(label);checks++;paths.Log("p3-check",new{passed=true,label});}
        async Task Wait(Func<bool> condition,string label)
        {var until=DateTime.UtcNow.AddSeconds(45);while(DateTime.UtcNow<until){if(dialogFailure!=null)throw dialogFailure;if(condition())return;await Task.Delay(50);}throw new TimeoutException(label);}
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {if(node is T match)yield return match;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        string Start(string command){int id=++sequence;pane.SendCommand(command+$"; Write-Host ('P3_END_'+'{id}='+$LASTEXITCODE)");return "P3_END_"+id;}
        async Task Ready(string source)
        {await Wait(()=>pane.RemoteSSH is {Running:true}&&pane.RemoteSSH.Ready.IsCompletedSuccessfully&&shell.Files.IsEnabled,"external SSH ready");Check(pane.RemoteFiles.Current?.Target.Source==source&&pane.SSH==null,"external source preserves local transport");}
        async Task Files()
        {
            if(visibleBrowser==null)Click(shell.Files);await Wait(()=>visibleBrowser?.Listed==true,"external file panel");
            var browser=visibleBrowser!;string source=Path.Combine(paths.Data,$"p3-upload-{sequence}.bin"),result=Path.Combine(paths.Data,$"p3-download-{sequence}.bin"),remote="/p3-"+Guid.NewGuid().ToString("N");
            File.WriteAllBytes(source,RandomNumberGenerator.GetBytes(32768));
            await browser.QueueFile(true,source,remote);Check((await browser.Transfers.Last().Transfer.Result).Phase=="Completed","external upload completes");
            await browser.QueueFile(false,result,remote);Check((await browser.Transfers.Last().Transfer.Result).Phase=="Completed"&&SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(result))),"external download hash matches");
        }
        async Task Exit(string end,int code)
        {pane.SendCommand("exit "+code);await Wait(()=>pane.RemoteFiles.Current==null&&pane.Snapshot().Contains(end+"="+code),"return to PowerShell");Check(!shell.Files.IsEnabled&&visibleBrowser==null,"external exit clears file context");}
        try
        {
            if(!Path.IsPathFullyQualified(keyPath)||!File.Exists(keyPath)||!hostPublic.StartsWith("ssh-ed25519 "))throw new ArgumentException("Explicit public fixture key required.");
            // A same-name vault entry intentionally cannot connect. External
            // config must work while the vault stays locked.
            await vault!.EditAsync(d=>d.Upsert(new SSHHost{Connection=new(){Alias="A2",Hostname="vault-must-not-be-used.invalid",User="fixture"}}));await vault.LockAsync();
            string config=Path.Combine(paths.Data,"p3-config"),passwordConfig=Path.Combine(paths.Data,"p3-password-config"),nativeConfig=Path.Combine(paths.Data,"p3-native-config"),known=Path.Combine(paths.Data,"p3-known-hosts");
            File.WriteAllText(config,$"Host A2 jump\n HostName 127.0.0.1\n Port 22332\n User fixture\n IdentityFile \"{keyPath}\"\n PreferredAuthentications publickey\n IdentitiesOnly yes\nHost strictbad\n HostName 127.0.0.1\n Port 22332\n User fixture\n IdentityFile \"{keyPath}-rejected\"\n PreferredAuthentications publickey\n IdentitiesOnly yes\n");
            File.WriteAllText(passwordConfig,"Host *\nPreferredAuthentications password\n");
            File.WriteAllText(known,"[127.0.0.1]:22332 "+hostPublic.Trim()+"\n");
            File.WriteAllText(nativeConfig,$"Host fixture\n HostName 127.0.0.1\n Port 22332\n User fixture\n IdentityFile \"{keyPath}\"\n PreferredAuthentications publickey\n IdentitiesOnly yes\n StrictHostKeyChecking yes\n UserKnownHostsFile \"{known}\"\n");
            bridgeDialogObserver=(dialog,kind)=>dialog.Opened+=async(_,_)=>
            {
                try
                {
                    await Task.Delay(100);
                    if(kind=="unlock")throw new Exception("External config attempted vault unlock");
                    if(kind=="host-key")Check(Find<TextBlock>(dialog).Any(t=>t.Text.Contains(fingerprint)),"external trust pinned to fixture");
                    if(kind=="credentials")
                    {credentials++;if(cancelCredential){cancelCredential=false;dialog.Hide();return;}foreach(var field in Find<PasswordBox>(dialog))field.Password="PUBLIC-BRIDGE-FIXTURE";}
                    var primary=Find<Button>(dialog).First(b=>b.Name=="PrimaryButton"||b.Content as string==dialog.PrimaryButtonText);Click(primary);
                }
                catch(Exception ex){dialogFailure=ex;dialog.Hide();}
            };
            string aliasEnd=Start($"ssh -F '{config}' A2");await Ready("openssh");
            Check(!vault.IsUnlocked&&credentials==0&&pane.RemoteFiles.Current?.Target.Alias=="A2","config alias uses its own key while same-name vault is locked");
            await Files();await Exit(aliasEnd,0);
            string directEnd=Start($"ssh -F '{passwordConfig}' -p22332 fixture@127.0.0.1");await Ready("openssh");await Files();
            Check(credentials==1&&!vault.IsUnlocked,"direct target prompts once without vault access");await Exit(directEnd,7);
            string rejectedEnd=Start($"ssh -F none -i '{keyPath}-rejected' -p22332 fixture@127.0.0.1");await Ready("openssh");
            Check(credentials==2,"server-rejected automatic key continues to one password prompt");await Exit(rejectedEnd,0);
            string strictEnd=Start($"ssh -F '{config}' strictbad");await Wait(()=>pane.Snapshot().Contains(strictEnd+"=125"),"strict key rejection");
            Check(credentials==2&&pane.RemoteFiles.Current==null,"explicit key-only rejection never prompts for password or retries native");
            string jumpEnd=Start($"ssh -F '{config}' -J jump A2");await Ready("openssh");await Files();
            Check(SSHSession.ActiveNativeSessions==2&&credentials==2,"jump and destination use config keys without password prompts");await Exit(jumpEnd,0);
            cancelCredential=true;string cancelled=Start($"ssh -F '{passwordConfig}' -p22332 fixture@127.0.0.1");
            await Wait(()=>pane.Snapshot().Contains(cancelled+"=125")&&pane.RemoteFiles.Current==null,"external credential cancellation");
            Check(credentials==3&&!vault.IsUnlocked&&!shell.Files.IsEnabled,"cancel auth creates no file binding or native retry");
            string nativeEnd=Start($"ssh -F '{nativeConfig}' fixture ion-p3-native-check");
            await Wait(()=>pane.Snapshot().Contains(nativeEnd+"=23")&&pane.Snapshot().Contains("P3_NATIVE_OK"),"native remote command");
            Check(pane.RemoteFiles.Current==null&&!shell.Files.IsEnabled,"remote command and unsupported config stay native");
            string pipeEnd=Start($"ssh -F '{nativeConfig}' fixture ion-p3-native-check | Out-String | Write-Host");
            await Wait(()=>pane.Snapshot().Contains(pipeEnd+"=23"),"native pipeline");Check(pane.RemoteFiles.Current==null,"pipeline retains native exit code without managed binding");
            await RetireClosedFiles();await Wait(()=>SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSFTPHandles==0,"external resources released");
            Check(true,"external connections release all native resources");
            paths.Log("p3-acceptance",new{passed=true,checks,credentials});
        }
        catch(Exception ex){paths.Log("p3-acceptance",new{passed=false,checks,type=ex.GetType().Name,error=ex.Message});throw;}
        finally{bridgeDialogObserver=null;}
    }
}
