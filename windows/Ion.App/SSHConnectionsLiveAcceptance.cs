using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
namespace Ion.App;

public partial class App
{
    async Task SSHConnectionsLiveAcceptance()
    {
        try
        {
            var args=Environment.GetCommandLineArgs();int index=Array.IndexOf(args,"--ux3-fixture-fingerprint");if(index<0||index+1>=args.Length||!args[index+1].StartsWith("SHA256:",StringComparison.Ordinal)||args[index+1].Length!=50)throw new ArgumentException("Explicit loopback fixture fingerprint required.");string fingerprint=args[index+1];int checks=0;Exception? failure=null;int credentialCount=0;
            void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;paths.Log("ux3-live-check",new{name});}
            static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
            async Task Wait(Func<bool> condition){var until=DateTime.UtcNow.AddSeconds(40);while(!condition()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(40);}if(!condition())throw new Exception("Live connection condition timed out");}
            void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
            await Task.Delay(500);EnsureVault();await vault!.CreateAsync("PUBLIC-UX3-LIVE-PASSWORD");await vault.EditAsync(d=>d.Upsert(new(){Connection=new(){Alias="A2",Hostname="vault.invalid"},Password="PUBLIC-UNUSED"}));await vault.LockAsync();
            string home=sshCatalogHomeOverride!;Directory.CreateDirectory(Path.Combine(home,".ssh"));File.WriteAllText(Path.Combine(home,".ssh","config"),"Host A2\n HostName 127.0.0.1\n User fixture\n Port 22324\n PreferredAuthentications password\n");externalQuickStamp="";await RefreshWorkbench();var summary=connectionRows.Single(r=>r.Alias=="A2");Check(summary.Entry is{Managed:false}&&!vault.IsUnlocked,"locked quick list exposes external same-name host only");
            bridgeDialogObserver=(d,kind)=>d.Opened+=async(_,_)=>{try{await Task.Delay(60);if(kind=="host-key")Check(Find<TextBlock>(d).Any(t=>t.Text.Contains(fingerprint)),"actual host-key dialog matches pinned public fixture");else if(kind=="credentials"){credentialCount++;foreach(var p in Find<PasswordBox>(d))p.Password="PUBLIC-SFTP-FIXTURE";}else throw new Exception("Unexpected vault unlock or other dialog: "+kind);Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));}catch(Exception ex){failure=ex;d.Hide();}};
            await OpenQuickConnection(summary);await Wait(()=>CurrentWorkspace?.Active.RemoteSSH is{Ready.IsCompletedSuccessfully:true});Check(!vault.IsUnlocked&&CurrentWorkspace!.Active.CatalogSource?.Id==summary.Entry!.Id,"external quick connection preserves source without unlocking vault");
            if(visibleBrowser==null)await ShowSFTP();await Wait(()=>visibleBrowser?.Listed==true);string local=Path.Combine(paths.Data,"PUBLIC-from-external.txt");var browser=visibleBrowser!;await browser.QueueFile(false,local,"/readme.txt");await browser.Transfers.Last().Transfer.Result;Check(File.ReadAllText(local)=="PUBLIC SFTP FIXTURE","external catalog terminal shares working SFTP session");
            var workspace=CurrentWorkspace!;Split();await Wait(()=>workspace.Count==2&&workspace.Active.RemoteSSH is{Ready.IsCompletedSuccessfully:true});Check(workspace.Active.CatalogSource?.Id==summary.Entry!.Id&&!vault.IsUnlocked,"split inherits external source instead of same-name vault alias");await DisconnectActive();await Wait(()=>!workspace.Active.Running);int before=tabs.TabItems.Count;ReconnectActiveSSH();await Wait(()=>tabs.TabItems.Count==before+1&&CurrentWorkspace?.Active.RemoteSSH is{Ready.IsCompletedSuccessfully:true});Check(CurrentWorkspace!.Active.CatalogSource?.Id==summary.Entry!.Id&&!vault.IsUnlocked,"reconnect retains external source and session ownership");Check(credentialCount==3,"three external sessions authenticate without a vault credential");
            var sessions=Workspaces.SelectMany(w=>w.Sessions).Distinct().ToArray();await RetireFileSessions(sessions);foreach(var s in sessions)s.Dispose();await Task.WhenAll(sessions.Select(s=>s.Completion));Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPSubsystems==0&&SSHSession.ActiveNativeSFTPHandles==0,"source-aware connect split reconnect releases all SSH and SFTP handles");bridgeDialogObserver=null;paths.Log("ux3-live-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){bridgeDialogObserver=null;paths.Log("ux3-live-acceptance",new{passed=false,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
