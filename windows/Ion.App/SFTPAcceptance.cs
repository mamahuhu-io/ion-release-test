using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using System.Security.Cryptography;
namespace Ion.App;

public partial class App
{
    // Explicit, fresh-data, loopback-only acceptance. Never uses the user's hosts or trust store.
    async Task U3Acceptance()
    {
        async Task Wait(Func<bool> condition,string label)
        {var until=DateTime.UtcNow.AddSeconds(25);while(DateTime.UtcNow<until){if(condition()){paths.Log("u3-check",new{passed=true,label});return;}await Task.Delay(100);}throw new Exception(label);}
        SSHHost Host(string user)=>new(){Connection=new(){Alias=user,Hostname="127.0.0.1",Port=22324,User=user},Authentication="password",Password="PUBLIC-SFTP-FIXTURE"};
        SSHSession Connect(SSHHost host)=>new([host],(_,_)=>Task.FromResult(true),(_,_)=>Task.FromResult<string[]?>(null));
        try
        {
            await Task.Delay(1000);var host=Host("slow-transfer");var session=Connect(host);await session.Ready.WaitAsync(TimeSpan.FromSeconds(25));
            var workspace=new WorkspaceView(host,session,settings,paths){CommandRequested=DispatchCommand};workspace.Changed+=WorkspaceChanged;workspace.TitleChanged+=QueueTitleRefresh;
            var tab=new TabViewItem{Header="U3 public",Tag=workspace};ConfigureTabMenu(tab);tabs.TabItems.Add(tab);tabs.SelectedItem=tab;
            await Wait(()=>workspace.Active.Rendered,"remote terminal rendered");
            workspace.Active.SendCommand("ion-title-start");
            await Wait(()=>workspace.Title=="slow-transfer: backend · vim" && ((SessionTabHeader)tab.Header).Identity is {Kind:SessionKind.SSH,Busy:true},"real SSH transport updates directory and program title");
            workspace.Rename("Pinned SSH");workspace.Active.SendCommand("ion-title-end");
            await Wait(()=>workspace.Active.TitleContext.Path=="/srv/idle","remote command finish reports idle location");
            if(workspace.Title!="Pinned SSH")throw new Exception("SSH manual title overridden");
            workspace.RestoreAutomaticTitle();await Wait(()=>workspace.Title=="slow-transfer: idle" && !((SessionTabHeader)tab.Header).Identity.Busy,"SSH automatic title restores current remote location");
            paths.Log("remote-title-acceptance",new{passed=true});
            await ShowSFTP();var first=visibleBrowser!;await Wait(()=>first.Listed,"remote directory loaded");
            await CheckTerminalLayout(workspace,"sftp-side-panel");
            string source=Path.Combine(paths.Data,"u3-source.bin"),download=Path.Combine(paths.Data,"u3-download.bin"),remote="/uploads/u3-ui-"+Guid.NewGuid().ToString("N");
            File.WriteAllBytes(source,RandomNumberGenerator.GetBytes(2*1024*1024));
            await first.QueueFile(true,source,remote);var upload=first.Transfers.Last().Transfer;
            await Wait(()=>upload.Progress.Phase=="Transferring","real upload active");
            HideFiles();if(visibleBrowser!=null)throw new Exception("panel not hidden");
            await upload.Result.WaitAsync(TimeSpan.FromMinutes(2));await Wait(()=>session.Running,"hidden transfer completed with SSH alive");
            await ShowSFTP();if(!ReferenceEquals(first,visibleBrowser))throw new Exception("browser state lost");
            await first.QueueFile(false,download,remote);await first.Transfers.Last().Transfer.Result.WaitAsync(TimeSpan.FromMinutes(2));
            if(!SHA256.HashData(File.ReadAllBytes(source)).SequenceEqual(SHA256.HashData(File.ReadAllBytes(download))))throw new Exception("roundtrip mismatch");
            var batchTask=await first.StartBatchAcceptance(source,remote+"-batch");
            await Wait(()=>first.Transfers.Any(x=>!x.Transfer.Result.IsCompleted),"batch execution accepted before hide");HideFiles();await batchTask;
            if(first.Transfers.Last().Transfer.Progress.Phase!="Completed")throw new Exception("hidden batch failed");await ShowSFTP();
            first.Navigate("/中文😀");await Wait(()=>first.DirectoryPath=="/中文😀","first session directory retained");
            var secondHost=Host("fixture");var second=Connect(secondHost);await second.Ready;
            var firstPane=workspace.Active;workspace.AddRemote(secondHost,second);var secondBrowser=visibleBrowser!;
            await Wait(()=>secondBrowser.Listed,"second SSH pane has own listing");
            if(ReferenceEquals(first,secondBrowser) || secondBrowser.DirectoryPath==first.DirectoryPath)throw new Exception("pane state mixed");
            firstPane.FocusInput();await Wait(()=>ReferenceEquals(first,visibleBrowser) && first.DirectoryPath=="/中文😀","active pane switches to correct host and directory");
            tabs.SelectedIndex=0;await Wait(()=>visibleBrowser==null,"local tab hides remote files without disposal");tabs.SelectedItem=tab;
            await Wait(()=>ReferenceEquals(first,visibleBrowser),"returning tab restores original browser");
            settings=settings with{SftpPanelWidth=510};SaveWorkspace();if(store.Load().Value.SftpPanelWidth!=510)throw new Exception("width persistence");
            shell.Width=800;await Wait(()=>shell.FileHeight.Height.Value==1 && shell.TerminalHost.Visibility==Visibility.Visible,"compact window stacks files below terminal");
            await CheckTerminalLayout(workspace,"sftp-stacked-panel");
            shell.Width=580;await Wait(()=>shell.TerminalHost.Visibility==Visibility.Collapsed,"narrow window shows files with hide action");shell.Width=double.NaN;
            if(Environment.GetCommandLineArgs().Contains("--u3-inspect")){paths.Log("u3-inspection",new{ready=true});return;}
            await first.QueueFile(true,source,remote+"-cancel");var cancelled=first.Transfers.Last().Transfer;first.CancelTransfers();try{await cancelled.Result;}catch{ }
            if(cancelled.Progress.Phase!="Cancelled")throw new Exception("explicit cancel failed");
            await first.QueueFile(true,source,remote+"-shutdown");var draining=first.Transfers.Last().Transfer;
            await RetireFileSessions([session]);if(!draining.Result.IsCompleted || draining.Progress.Phase!="Cancelled" || !session.Running || !second.Running)throw new Exception("shutdown isolation failed");
            await RetireFileSessions([second]);paths.Log("u3-acceptance",new{passed=true,phase="transfer-hide-isolation-layout-drain"});
            closeApproved=true;window.Close();
        }
        catch(Exception ex){paths.Log("u3-acceptance",new{passed=false,error=ex.Message});ShowError(ex.Message);}
    }
}
