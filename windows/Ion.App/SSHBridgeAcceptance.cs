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
    // Explicit fresh-data acceptance only. All hosts are the fixed public
    // loopback fixture; dialogs are driven through real controls and buttons.
    async Task SSHBridgeAcceptance()
    {
        Exception? dialogFailure=null;int checks=0,unlockCount=0,keyCount=0,credentialCount=0,sequence=0;
        bool cancelUnlock=false,cancelClose=false;
        const string password="PUBLIC-P2-VAULT-2026!";
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {
            if(node is T match)yield return match;
            for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;
        }
        void Check(bool condition,string label){if(!condition)throw new Exception(label);checks++;paths.Log("p2-check",new{passed=true,label});}
        async Task Wait(Func<bool> condition,string label,int seconds=30)
        {
            var until=DateTime.UtcNow.AddSeconds(seconds);
            while(DateTime.UtcNow<until){if(dialogFailure!=null)throw dialogFailure;if(condition())return;await Task.Delay(50);}
            throw new TimeoutException(label);
        }
        void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        string Start(TerminalView pane,string alias)
        {
            int id=++sequence;pane.SendCommand($"ssh --ion-vault {alias}; Write-Host ('P2_END_' + '{id}=' + $LASTEXITCODE)");return "P2_END_"+id;
        }
        try
        {
            string[] args=Environment.GetCommandLineArgs();int index=Array.IndexOf(args,"--bridge-fixture-fingerprint");
            if(index<0||index+1>=args.Length||!args[index+1].StartsWith("SHA256:",StringComparison.Ordinal)||args[index+1].Length!=50||Convert.FromBase64String(args[index+1][7..]+"=").Length!=32)throw new ArgumentException("Explicit SHA-256 fixture fingerprint required.");
            string fingerprint=args[index+1];
            await Wait(()=>CurrentWorkspace?.Active.Rendered==true && CurrentWorkspace.Active.Snapshot().Contains("PS "),"initial local shell",90);
            EnsureVault();_ = await vault.CreateAsync(password);
            await vault.EditAsync(d=>
            {
                foreach(string alias in new[]{"fixture","fixture-second"})d.Upsert(new SSHHost{Connection=new(){Alias=alias,Hostname="127.0.0.1",Port=22332,User="fixture"},Authentication="password"});
            });
            await vault.LockAsync();
            bridgeDialogObserver=(dialog,kind)=>dialog.Opened+=async(_,_)=>
            {
                try
                {
                    await Task.Delay(100);
                    Button Primary()=>Find<Button>(dialog).First(b=>b.Name=="PrimaryButton"||b.Content as string==dialog.PrimaryButtonText);
                    if(kind=="unlock")
                    {
                        unlockCount++;
                        if(cancelUnlock){cancelUnlock=false;dialog.Hide();return;}
                        var field=Find<PasswordBox>(dialog).Single();
                        if(unlockCount==1)
                        {
                            field.Password="PUBLIC-WRONG-PASSWORD";Click(Primary());
                            await Wait(()=>dialog.IsPrimaryButtonEnabled && Find<TextBlock>(dialog).Any(t=>t.Text.Contains("解锁失败")||t.Text.Contains("Unlock failed")),"bad vault password remains in dialog");
                        }
                        field.Password=password;
                    }
                    if(kind=="host-key")
                    {
                        keyCount++;Check(Find<TextBlock>(dialog).Any(t=>t.Text.Contains(fingerprint)),"actual host-key dialog matches pinned fixture fingerprint");
                    }
                    if(kind=="credentials")
                    {credentialCount++;foreach(var field in Find<PasswordBox>(dialog))field.Password="PUBLIC-BRIDGE-FIXTURE";}
                    if(kind=="close" && cancelClose){cancelClose=false;dialog.Hide();return;}
                    Click(Primary());
                }
                catch(Exception ex){dialogFailure=ex;dialog.Hide();}
            };
            var workspace=CurrentWorkspace!;var pane=workspace.Active;var tab=(TabViewItem)tabs.SelectedItem;int tabsBefore=tabs.TabItems.Count;
            string first=Start(pane,"fixture");
            await Wait(()=>pane.RemoteSSH is {Running:true} && pane.RemoteSSH.Ready.IsCompletedSuccessfully && shell.Files.IsEnabled,"first bridge ready");
            Check(tabs.TabItems.Count==tabsBefore && ReferenceEquals(workspace.Active,pane) && pane.SSH==null,"PowerShell keeps same tab, pane and local ConPTY transport");
            Check(unlockCount==1 && keyCount==1 && credentialCount==1,"real unlock retry, host trust and one credential dialog completed");
            var session=pane.RemoteSSH!;
            Click(shell.Files);await Wait(()=>visibleBrowser?.Listed==true,"SFTP from folder button");var browser=visibleBrowser!;
            Check(ReferenceEquals(pane.RemoteFiles.Current?.Session,session) && SSHSession.ActiveNativeSessions==1,"folder borrows the terminal SSH connection");
            string source=Path.Combine(paths.Data,"public-upload.bin"),download=Path.Combine(paths.Data,"public-download.bin"),remote="/p2-"+Guid.NewGuid().ToString("N");
            File.WriteAllBytes(source,RandomNumberGenerator.GetBytes(2*1024*1024));
            await browser.QueueFile(true,source,remote);var upload=browser.Transfers.Last().Transfer;
            await Wait(()=>upload.Progress.Phase=="Transferring","upload active");Click(shell.Files);
            Check(visibleBrowser==null&&!upload.Result.IsCompleted,"hide panel preserves an active transfer");
            pane.SendCommand("printf 'P2_%s\\n' ALIVE");await Wait(()=>pane.Snapshot().Contains("P2_ALIVE"),"terminal usable during SFTP");
            Check((await upload.Result).Phase=="Completed","hidden upload completes");
            Click(shell.Files);await Wait(()=>ReferenceEquals(browser,visibleBrowser),"same browser reopened");
            await browser.QueueFile(false,download,remote);Check((await browser.Transfers.Last().Transfer.Result).Phase=="Completed" && SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(download))),"SFTP download matches source bytes");
            browser.Navigate("/中文😀");await Wait(()=>browser.DirectoryPath=="/中文😀","first browser navigates");
            workspace.Add(settings.Profile(settings.DefaultProfile));var second=workspace.Active;
            await Wait(()=>second.Rendered&&second.Snapshot().Contains("PS "),"second local pane ready");
            Check(visibleBrowser==null&&!shell.Files.IsEnabled,"local pane hides remote files and disables folder");
            string secondEnd=Start(second,"fixture-second");
            await Wait(()=>second.RemoteSSH is {Running:true} && visibleBrowser?.Listed==true,"second bridge and browser ready");var secondBrowser=visibleBrowser!;
            Check(!ReferenceEquals(secondBrowser,browser)&&secondBrowser.DirectoryPath!="/中文😀"&&SSHSession.ActiveNativeSessions==2,"two bridged panes have separate file browsers and sessions");
            pane.FocusInput();await Wait(()=>ReferenceEquals(browser,visibleBrowser)&&browser.DirectoryPath=="/中文😀","switch back preserves first directory");
            NewTab();await Wait(()=>visibleBrowser==null&&!shell.Files.IsEnabled,"local tab hides files");tabs.SelectedItem=tab;
            await Wait(()=>ReferenceEquals(browser,visibleBrowser),"return restores original pane browser");
            await browser.QueueFile(true,source,remote+"-keep");var keep=browser.Transfers.Last().Transfer;
            await Wait(()=>keep.Progress.Phase=="Transferring","cancel-disconnect upload active");cancelClose=true;
            await DisconnectActive();Check(session.Running,"cancel disconnect keeps original session");await keep.Result;
            await browser.QueueFile(true,source,remote+"-cancel");var cancelled=browser.Transfers.Last().Transfer;
            await Wait(()=>cancelled.Progress.Phase=="Transferring","disconnect upload active");await DisconnectActive();
            await Wait(()=>pane.RemoteFiles.Current==null&&pane.Snapshot().Contains(first+"=255"),"disconnect returns PowerShell");
            Check(cancelled.Result.IsCompleted&&cancelled.Progress.Phase=="Cancelled"&&second.RemoteSSH?.Running==true,"confirmed disconnect drains files and preserves sibling session");
            pane.SendCommand("Write-Host ('P2_LOCAL_'+'OK')");await Wait(()=>pane.Snapshot().Contains("P2_LOCAL_OK"),"local shell recovers");
            Check(!shell.Files.IsEnabled&&visibleBrowser==null,"disconnect immediately clears folder and panel state");
            second.FocusInput();await Wait(()=>ReferenceEquals(secondBrowser,visibleBrowser),"sibling browser survives");second.SendCommand("exit 0");
            await Wait(()=>second.RemoteFiles.Current==null&&second.Snapshot().Contains(secondEnd+"=0"),"remote exit returns sibling PowerShell");
            await Wait(()=>SSHSession.ActiveNativeSessions==0,"all remote sessions released");
            Check(unlockCount==1&&keyCount==1&&credentialCount==2,"opening files and switching panes never reauthenticates");
            await vault.LockAsync();pane.FocusInput();cancelUnlock=true;string denied=Start(pane,"fixture");
            await Wait(()=>pane.Snapshot().Contains(denied+"=125"),"unlock cancellation returns helper failure");
            Check(!vault.IsUnlocked&&pane.RemoteFiles.Current==null&&SSHSession.ActiveNativeSessions==0,"cancel unlock creates no SSH or native fallback");
            string unknown=Start(pane,"missing-alias");await Wait(()=>pane.Snapshot().Contains(unknown+"=125"),"missing explicit alias fails");
            Check(keyCount==1&&credentialCount==2&&pane.RemoteFiles.Current==null,"unknown vault alias never falls back to an external target");
            pane.SendCommand("ssh -V; Write-Host ('P2_NATIVE_'+'RETURN='+$LASTEXITCODE)");await Wait(()=>pane.Snapshot().Contains("P2_NATIVE_RETURN=0"),"native SSH dispatch after managed exit");
            Check(true,"native version command remains usable without managed context");
            await RetireClosedFiles();await Wait(()=>fileBrowsers.Count==0,"all borrowed file browsers retired");
            Check(SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSFTPHandles==0,"all native file resources released");
            int external=Array.IndexOf(args,"--bridge-external-key"),hostKey=Array.IndexOf(args,"--bridge-host-public");
            if(external>=0&&external+1<args.Length&&hostKey>=0&&hostKey+1<args.Length)
                await SSHExternalAcceptance(pane,fingerprint,args[external+1],File.ReadAllText(args[hostKey+1]));
            bridgeDialogObserver=null;paths.Log("p2-acceptance",new{passed=true,checks,unlockCount,keyCount,credentialCount});closeApproved=true;window.Close();
        }
        catch(Exception ex)
        {
            bridgeDialogObserver=null;paths.Log("p2-acceptance",new{passed=false,checks,type=ex.GetType().Name,error=ex.Message});
            foreach(var workspace in Workspaces)workspace.Dispose();closeApproved=true;window.Close();
        }
    }
}
