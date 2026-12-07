using Ion.Platform;
using Ion.Platform.SSHBridge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Windows.ApplicationModel.DataTransfer;
namespace Ion.App;

sealed partial class SFTPBrowserDialog
{
    string FollowLabel=>followTerminal.Content is TextBlock text?text.Text:followTerminal.Content as string??"";
    internal bool DirectoryHintMatches(string state)=>state switch
    {
        "disabled"=>(FollowLabel is "Follow terminal (setup required)" or "跟随终端（未启用）")&&directoryHint.Visibility==Visibility.Visible&&(directoryHint.Text.Contains("More")||directoryHint.Text.Contains("更多"))&&(directoryHint.Text.Contains("reconnect")||directoryHint.Text.Contains("重连")),
        "waiting"=>(FollowLabel is "Follow terminal (awaiting setup)" or "跟随终端（等待启用）")&&directoryHint.Visibility==Visibility.Visible&&(directoryHint.Text.Contains("Paste and execute")||directoryHint.Text.Contains("粘贴并执行")),
        "ready"=>(FollowLabel is "Follow terminal" or "跟随终端")&&directoryHint.Visibility==Visibility.Collapsed,
        _=>false
    };
    internal async Task<string> CopyDirectorySetupThroughMenu()
    {
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        var more=Find<DropDownButton>(Surface!).Single(b=>b.Flyout is MenuFlyout menu&&menu.Items.OfType<MenuFlyoutItem>().Any(i=>i.Text is "Copy directory reporting setup command" or "复制目录跟随启用命令"));
        var menu=(MenuFlyout)more.Flyout;menu.ShowAt(more);await Task.Delay(100);
        var item=menu.Items.OfType<MenuFlyoutItem>().Single(i=>i.Text is "Copy directory reporting setup command" or "复制目录跟随启用命令");
        ((IInvokeProvider)new MenuFlyoutItemAutomationPeer(item).GetPattern(PatternInterface.Invoke)).Invoke();menu.Hide();
        await Task.Delay(80);return await Clipboard.GetContent().GetTextAsync();
    }
}
public partial class App
{
    // Explicit opt-in real A2 test only. Existing external configuration and trust,
    // fresh app data, no new credentials/transfers or permanent profile changes.
    async Task SFTPRealDirectoryAcceptance()
    {
        TerminalView? pane=null;int checks=0;string stage="startup";Exception? dialogFailure=null;
        void Check(bool ok,string label){if(!ok)throw new Exception(label);checks++;paths.Log("a2-directory-check",new{passed=true,label});}
        async Task Wait(Func<bool> ready,string label,int seconds=45)
        {stage=label;var until=DateTime.UtcNow.AddSeconds(seconds);while(DateTime.UtcNow<until){if(dialogFailure!=null)throw dialogFailure;if(ready())return;await Task.Delay(40);}throw new TimeoutException(label);}
        void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        try
        {
            UILanguage.Current="en-US";
            string trust=Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"Ion","Windows-Preview-W6","ssh-vault","known-hosts.json");
            if(!File.Exists(trust))throw new IOException("Existing preview host trust required; no new host key will be accepted.");
            Directory.CreateDirectory(Path.Combine(paths.Data,"ssh-vault"));File.Copy(trust,Path.Combine(paths.Data,"ssh-vault","known-hosts.json"));
            var resolved=SSHExternalConfig.Resolve(["A2"]);Check(resolved.Target is{Source:"openssh",Alias:"A2"},"A2 resolves from existing external config");
            bridgeDialogObserver=(dialog,kind)=>dialog.Opened+=(_,_)=>{dialogFailure=new Exception("Unexpected authentication/trust dialog: "+kind);dialog.Hide();};
            await Wait(()=>CurrentWorkspace?.Active.Rendered==true&&CurrentWorkspace.Active.Snapshot().Contains("PS "),"local PowerShell",90);
            pane=CurrentWorkspace!.Active;
            for(int round=1;round<=2;round++)
            {
                int exitCode=round==1?7:0;string end="ION_A2_DIRECTORY_DONE_"+round+"="+exitCode;
                pane.SendCommand("ssh A2; Write-Host ('ION_A2_DIRECTORY_DONE_'+'"+round+"='+$LASTEXITCODE)");
                await Wait(()=>pane.RemoteSSH is{Ready.IsCompletedSuccessfully:true}&&shell.Files.IsEnabled,"real ssh A2 ready");var session=pane.RemoteSSH!;
                if(visibleBrowser==null)Click(shell.Files);await Wait(()=>visibleBrowser?.Listed==true&&!visibleBrowser.Listing,"A2 SFTP initial listing");var browser=visibleBrowser!;
                bool manual=Environment.GetEnvironmentVariable("ION_SFTP_DIRECTORY_FOLLOW")=="0";
                if(manual)
                {
                    Check(session.RemoteDirectory.Current is{State:"disabled",Path:null},"fresh A2 connection has no inherited report");Check(browser.DirectoryHintMatches("disabled"),"uninitialized follow intent is explicitly labelled as requiring setup");
                    string command=await browser.CopyDirectorySetupThroughMenu();Check(command.StartsWith("eval ",StringComparison.Ordinal)&&session.RemoteDirectory.Current.State=="waiting","More menu copies current-session setup and arms tracker");Check(browser.DirectoryHintMatches("waiting"),"copied setup is waiting for execution rather than labelled as active");
                    pane.FocusInput();pane.PasteCommandForAcceptance(command);
                    await Wait(()=>session.RemoteDirectory.Current is{State:"ready",Path:not null},"A2 initial private directory report");Check(true,"existing A2 hook emits initial report");
                }
                else
                {
                    Check(session.DirectoryInitialization=="automatic","A2 startup selected automatic integration after read-only capability probe");
                    await Wait(()=>session.RemoteDirectory.Current is{State:"ready",Path:not null},"automatic A2 first directory report");
                    Check(true,"fresh A2 shell reports directory without copy paste or setup input");
                    await Wait(()=>browser.DirectoryPath==session.RemoteDirectory.Current.Path&&!browser.Listing,"A2 initial automatic follow");
                    Check(browser.FollowsTerminalDirectory&&browser.DirectoryHintMatches("ready"),"initial automatic report drives the real file panel");
                }
                pane.SendCommand("cd /usr");await Wait(()=>session.RemoteDirectory.Current.Path=="/usr","A2 cd /usr report");Check(true,"A2 hook reports cd /usr");
                await Wait(()=>browser.DirectoryPath=="/usr"&&!browser.Listing,"A2 browser follows /usr");Check(browser.FollowsTerminalDirectory,"SFTP follows real A2 /usr");Check(browser.DirectoryHintMatches("ready"),"valid report removes setup hint and restores normal follow label");
                browser.Navigate("/");await Wait(()=>browser.DirectoryPath=="/"&&!browser.Listing,"manual navigation /");
                pane.SendCommand("cd /var");await Wait(()=>session.RemoteDirectory.Current.Path=="/var","A2 cd /var report");Check(!browser.FollowsTerminalDirectory&&browser.DirectoryPath=="/","manual navigation protects file path");
                browser.FollowsTerminalDirectory=true;await Wait(()=>browser.DirectoryPath=="/var"&&!browser.Listing,"resume follows /var");Check(true,"resume follows latest A2 report");
                checks+=await browser.CheckFollowNavigationControls();pane.FocusInput();
                if(!manual&&round==1)
                {
                    pane.SendCommand("sleep 10");await Wait(()=>session.RemoteDirectory.Current.State=="busy","remote command busy before Ctrl+C");
                    await Task.Delay(250);var interrupted=System.Diagnostics.Stopwatch.StartNew();pane.InterruptForAcceptance();
                    await Wait(()=>session.RemoteDirectory.Current.State=="ready","Ctrl+C restores automatic directory report");
                    Check(interrupted.Elapsed<TimeSpan.FromSeconds(8)&&ReferenceEquals(pane.RemoteSSH,session)&&session.Running,"Ctrl+C interrupts only the remote command and restores automatic following");
                }
                pane.SendCommand("ion_cwd_off");await Wait(()=>session.RemoteDirectory.Current.State=="disabled","explicit hook removal");Check(true,"existing hook can be removed from current shell");
                pane.SendCommand("exit "+exitCode);await Wait(()=>pane.RemoteSSH==null&&pane.Snapshot().Contains(end),"normal exit to local PowerShell");
                await RetireClosedFiles();await Wait(()=>SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"A2 resources released");Check(!shell.Files.IsEnabled,"exit retires file panel and native resources");
            }
            paths.Log("a2-directory-acceptance",new{passed=true,checks,rounds=2,automatic=Environment.GetEnvironmentVariable("ION_SFTP_DIRECTORY_FOLLOW")!="0"});bridgeDialogObserver=null;closeApproved=true;window.Close();
        }
        catch(Exception ex)
        {
            // Explicit diagnostic mode only. No terminal content, commands, keys,
            // tokens or credentials are written into its result.
            paths.Log("a2-directory-acceptance",new{passed=false,checks,stage,type=ex.GetType().Name,error=ex.Message,report=pane?.RemoteSSH?.RemoteDirectory.Current.State,browserMatchesKnownTarget=visibleBrowser?.DirectoryPath is "/" or "/usr" or "/var",following=visibleBrowser?.FollowsTerminalDirectory,listing=visibleBrowser?.Listing,listingFailed=visibleBrowser?.LastFailedDirectory!=null});
            bridgeDialogObserver=null;foreach(var workspace in Workspaces)workspace.Dispose();closeApproved=true;window.Close();
        }
    }
}
