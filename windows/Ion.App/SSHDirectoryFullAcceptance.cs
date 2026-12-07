using System.Security.Cryptography;
using Ion.Platform;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;

namespace Ion.App;

public partial class App
{
    async Task SSHDirectoryFullAcceptance(TerminalView pane)
    {
        int checks=0;
        void Check(bool value,string label){if(!value)throw new Exception(label);checks++;paths.Log("p4-full-check",new{passed=true,label});}
        async Task Wait(Func<bool> condition,string label)
        {var end=DateTime.UtcNow.AddSeconds(45);while(DateTime.UtcNow<end){if(condition())return;await Task.Delay(40);}throw new TimeoutException(label);}
        var size=window.AppWindow.Size;
        try
        {
            pane.SendCommand("ssh --ion-vault fixture; Write-Host ('P4_FULL_'+'A='+$LASTEXITCODE)");
            await Wait(()=>pane.RemoteSSH?.Ready.IsCompletedSuccessfully==true&&visibleBrowser?.Listed==true,"full first SSH");
            var first=pane.RemoteSSH!;var browser=visibleBrowser!;string home=browser.DirectoryPath!;
            pane.SendCommand(browser.PrepareDirectoryReporting());await Wait(()=>first.RemoteDirectory.Current.Path==home,"first reporting");
            var workspace=CurrentWorkspace!;workspace.Add(settings.Profile(settings.DefaultProfile));var sibling=workspace.Active;
            await Wait(()=>sibling.Rendered&&sibling.Snapshot().Contains("PS "),"sibling PowerShell");
            sibling.SendCommand("ssh --ion-vault fixture; Write-Host ('P4_FULL_'+'B='+$LASTEXITCODE)");
            await Wait(()=>sibling.RemoteSSH?.Ready.IsCompletedSuccessfully==true&&visibleBrowser?.Listed==true,"sibling SSH");
            var second=sibling.RemoteSSH!;var other=visibleBrowser!;
            sibling.SendCommand(other.PrepareDirectoryReporting());await Wait(()=>second.RemoteDirectory.Current.Path==home,"second reporting");
            sibling.SendCommand("mkdir -p isolation; cd isolation");await Wait(()=>other.DirectoryPath==home+"/isolation"&&!other.Listing,"second directory");
            Check(!ReferenceEquals(first,second)&&first.RemoteDirectory.Current.Path==home&&other.DirectoryPath!=browser.DirectoryPath,"two panes isolate sessions directory hints and file paths");
            pane.FocusInput();await Wait(()=>ReferenceEquals(browser,visibleBrowser),"first browser restored");
            string source=Path.Combine(paths.Data,"p4-full-source.bin"),result=Path.Combine(paths.Data,"p4-full-result.bin"),target=home+"/p4-full-"+Guid.NewGuid().ToString("N");
            File.WriteAllBytes(source,RandomNumberGenerator.GetBytes(2*1024*1024));
            await browser.QueueFile(true,source,target);var transfer=browser.Transfers.Last().Transfer;
            await Wait(()=>transfer.Progress.Phase=="Transferring","active transfer");
            window.AppWindow.Resize(new(){Width=Math.Max(1000,size.Width-120),Height=Math.Max(700,size.Height-80)});
            pane.SendCommand("cd '中文😀 space'");sibling.FocusInput();await Wait(()=>ReferenceEquals(other,visibleBrowser),"switch during transfer");
            Check(!transfer.Result.IsCompleted&&other.DirectoryPath==home+"/isolation","switching panes preserves the active transfer and sibling path");
            Check((await transfer.Result).Phase=="Completed","resize and terminal input coexist with the active SFTP transfer");
            pane.FocusInput();await Wait(()=>ReferenceEquals(browser,visibleBrowser)&&browser.DirectoryPath==home+"/中文😀 space"&&!browser.Listing,"latest first directory");
            await browser.QueueFile(false,result,target);Check((await browser.Transfers.Last().Transfer.Result).Phase=="Completed"&&SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(result))),"directory follow never changes queued transfer absolute target or bytes");
            await browser.QueueFile(true,source,target+"-keep");var keep=browser.Transfers.Last().Transfer;await Wait(()=>keep.Progress.Phase=="Transferring","close cancel transfer");
            var previousObserver=bridgeDialogObserver;
            bridgeDialogObserver=(dialog,kind)=>{if(kind=="close")dialog.Opened+=(_,_)=>dialog.Hide();else previousObserver?.Invoke(dialog,kind);};
            try{await DisconnectActive();}finally{bridgeDialogObserver=previousObserver;}
            Check(first.Running&&second.Running,"cancel disconnect preserves both sessions and transfer");await keep.Result;
            await browser.QueueFile(true,source,target+"-drop");var interrupted=browser.Transfers.Last().Transfer;await Wait(()=>interrupted.Progress.Phase=="Transferring","drop active transfer");
            pane.SendCommand("printf 'drop:%s' \"$ION_FIXTURE_ID\" > \"$ION_FIXTURE_CONTROL\"");
            await Wait(()=>pane.RemoteFiles.Current==null&&pane.Snapshot().Contains("P4_FULL_A=255")&&interrupted.Result.IsCompleted,"transport drop and queue drain");
            Check(first.RemoteDirectory.Current is {State:"closed",Path:null}&&!shell.Files.IsEnabled&&second.Running,"transport drop clears directory and folder without touching sibling");
            Check(interrupted.Progress.Phase is "Failed" or "Cancelled" or "OutcomeUnknown","interrupted transfer terminates with explicit recoverable failure state");
            pane.SendCommand("ssh --ion-vault fixture; Write-Host ('P4_FULL_'+'NEW='+$LASTEXITCODE)");
            await Wait(()=>pane.RemoteSSH?.Ready.IsCompletedSuccessfully==true&&visibleBrowser?.Listed==true,"fresh reconnect");
            Check(!ReferenceEquals(pane.RemoteSSH,first)&&!ReferenceEquals(visibleBrowser,browser)&&(pane.RemoteSSH!.DirectoryInitialization=="automatic"?pane.RemoteSSH.RemoteDirectory.Current.State is "waiting" or "ready":pane.RemoteSSH.RemoteDirectory.Current is {State:"disabled",Path:null}),"reconnect creates new browser and tracker without stale cwd or token");
            sibling.FocusInput();sibling.SendCommand("exit 0");await Wait(()=>sibling.RemoteSSH==null&&sibling.Snapshot().Contains("P4_FULL_B=0"),"sibling exit");
            pane.FocusInput();pane.SendCommand("exit 0");await Wait(()=>pane.RemoteSSH==null&&pane.Snapshot().Contains("P4_FULL_NEW=0"),"reconnected exit");
            await RetireClosedFiles();await Wait(()=>SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"full resources released");
            Check(true,"fault reconnect and both pane exits release all SSH/SFTP resources");
            paths.Log("p4-full-acceptance",new{passed=true,checks});
        }
        catch(Exception ex){paths.Log("p4-full-acceptance",new{passed=false,checks,type=ex.GetType().Name,error=ex.Message});throw;}
        finally{window.AppWindow.Resize(size);}
    }
}
