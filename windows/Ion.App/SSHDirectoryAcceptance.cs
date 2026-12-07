using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;

public partial class App
{
    // Explicit fresh-data mode only, one fixed loopback fixture, real UI auth.
    async Task SSHDirectoryAcceptance()
    {
        int checks=0,credentials=0;Exception? dialogFailure=null;TerminalView? pane=null;
        void Check(bool value,string label){if(!value)throw new Exception(label);checks++;paths.Log("p4-check",new{passed=true,label});}
        async Task Wait(Func<bool> condition,string label,int seconds=45)
        {var until=DateTime.UtcNow.AddSeconds(seconds);while(DateTime.UtcNow<until){if(dialogFailure!=null)throw dialogFailure;if(condition())return;await Task.Delay(40);}throw new TimeoutException(label);}
        static IEnumerable<T> Find<T>(DependencyObject node) where T:DependencyObject
        {if(node is T match)yield return match;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var child in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return child;}
        void Click(Button button)=>((IInvokeProvider)new ButtonAutomationPeer(button).GetPattern(PatternInterface.Invoke)).Invoke();
        try
        {
            string[] args=Environment.GetCommandLineArgs();int index=Array.IndexOf(args,"--directory-fixture-fingerprint");
            if(index<0||index+1>=args.Length||!args[index+1].StartsWith("SHA256:",StringComparison.Ordinal)||args[index+1].Length!=50||Convert.FromBase64String(args[index+1][7..]+"=").Length!=32)throw new ArgumentException("Pinned fixture fingerprint required.");
            string pin=args[index+1];
            await Wait(()=>CurrentWorkspace?.Active.Rendered==true&&CurrentWorkspace.Active.Snapshot().Contains("PS "),"initial local shell",90);
            EnsureVault();_ = await vault.CreateAsync("PUBLIC-P4-VAULT-2026!");
            await vault.EditAsync(d=>d.Upsert(new SSHHost{Connection=new(){Alias="fixture",Hostname="127.0.0.1",Port=22334,User="fixture"},Authentication="password"}));
            bridgeDialogObserver=(dialog,kind)=>dialog.Opened+=async(_,_)=>
            {
                try
                {
                    await Task.Delay(80);
                    if(kind=="host-key")Check(Find<TextBlock>(dialog).Any(t=>t.Text.Contains(pin)),"real host-key dialog pinned to directory fixture");
                    if(kind=="credentials"){credentials++;foreach(var field in Find<PasswordBox>(dialog))field.Password="PUBLIC-BRIDGE-FIXTURE";}
                    var primary=Find<Button>(dialog).First(b=>b.Name=="PrimaryButton"||b.Content as string==dialog.PrimaryButtonText);Click(primary);
                }
                catch(Exception ex){dialogFailure=ex;dialog.Hide();}
            };
            pane=CurrentWorkspace!.Active;
            pane.SendCommand("ssh --ion-vault fixture; Write-Host ('P4_END_'+'LOCAL='+$LASTEXITCODE)");
            await Wait(()=>pane.RemoteSSH is {Running:true}&&pane.RemoteSSH.Ready.IsCompletedSuccessfully&&shell.Files.IsEnabled,"SSH ready");
            var session=pane.RemoteSSH!;Click(shell.Files);await Wait(()=>visibleBrowser?.Listed==true,"file browser ready");var browser=visibleBrowser!;
            string home=browser.DirectoryPath!;
            if(session.DirectoryInitialization=="automatic"||args.Contains("--p4-auto"))
            {
                Check(session.DirectoryInitialization=="automatic"&&credentials==1,"startup automatically installs the existing hook on the authenticated shell");
                await Wait(()=>session.RemoteDirectory.Current is{State:"ready",Path:not null}&&browser.DirectoryPath==home&&!browser.Listing,"automatic initial report");
                Check(true,"fresh shell reports cwd without setup input");
                pane.SendCommand("mkdir -p 'standard 中文'; cd 'standard 中文'");
                await Wait(()=>session.RemoteDirectory.Current.Path==home+"/standard 中文"&&browser.DirectoryPath==home+"/standard 中文"&&!browser.Listing,"automatic Unicode follow");
                Check(true,"automatically initialized shell follows Unicode cd");
                checks+=await browser.CheckFollowNavigationControls();pane.FocusInput();
                pane.SendCommand("cd ..");await Wait(()=>session.RemoteDirectory.Current.Path==home,"automatic return home");
            }
            else
            {
                Check(session.RemoteDirectory.Current.State=="disabled"&&credentials==1,"no remote command or directory hook is injected on connection");
                // Test an already configured standard shell report without calling the
                // application's private setup command. The fixture is an isolated Bash.
                pane.SendCommand("PROMPT_COMMAND='printf \"\\033]7;file://127.0.0.1%s\\007\" \"$PWD\"'");
                await Wait(()=>session.RemoteDirectory.Current is{State:"ready",Path:not null}&&browser.DirectoryPath==home&&!browser.Listing,"standard OSC7 prompt reports without private setup");
                Check(true,"existing standard shell reports enable following without the private setup command");
                pane.SendCommand("mkdir -p 'standard 中文'; cd 'standard 中文'");
                await Wait(()=>session.RemoteDirectory.Current.Path==home+"/standard 中文"&&browser.DirectoryPath==home+"/standard 中文"&&!browser.Listing,"standard raw UTF8 cwd follows");
                Check(true,"standard reports follow real Bash cd including Unicode");
                checks+=await browser.CheckFollowNavigationControls();pane.FocusInput();
                pane.SendCommand("cd ..; unset PROMPT_COMMAND");await Wait(()=>pane.Snapshot().Contains("PROBE$"),"standard fixture prompt restored");
            }
            string command=browser.PrepareDirectoryReporting();pane.SendCommand(command);
            await Wait(()=>session.RemoteDirectory.Current is {State:"ready",Path:not null},"remote temporary hook enabled");
            Check(session.RemoteDirectory.Current.Path==home,"real remote Bash/Zsh prompt reports the SFTP namespace");
            pane.SendCommand("mkdir -p '中文😀 space'; cd '中文😀 space'");
            try{await Wait(()=>session.RemoteDirectory.Current.Path==home+"/中文😀 space"&&browser.DirectoryPath==home+"/中文😀 space"&&!browser.Listing,"follow Unicode cwd");}catch{throw new Exception($"follow Unicode cwd: report={session.RemoteDirectory.Current}, browser={browser.DirectoryPath}, follows={browser.FollowsTerminalDirectory}, listing={browser.Listing}, status={browser.ListingStatus}");}
            Check(browser.FollowsTerminalDirectory,"Unicode directory change follows in same browser and SSH session");
            browser.Navigate(home);await Wait(()=>browser.DirectoryPath==home&&!browser.Listing,"manual home navigation");
            pane.SendCommand("mkdir -p other; cd other");await Wait(()=>session.RemoteDirectory.Current.Path==home+"/中文😀 space/other","remote cwd after manual lock");
            Check(!browser.FollowsTerminalDirectory&&browser.DirectoryPath==home,"manual navigation locks file path against later shell reports");
            browser.FollowsTerminalDirectory=true;await Wait(()=>browser.DirectoryPath==session.RemoteDirectory.Current.Path&&!browser.Listing,"resume follow");
            Check(true,"follow switch resumes latest remote directory");
            string hidden=browser.DirectoryPath!;Click(shell.Files);pane.SendCommand("cd ..");
            await Wait(()=>session.RemoteDirectory.Current.Path==home+"/中文😀 space","hidden remote cwd");await Task.Delay(150);
            Check(visibleBrowser==null&&browser.DirectoryPath==hidden&&!browser.Listing,"hidden panel receives hints without starting directory queries");
            Click(shell.Files);await Wait(()=>ReferenceEquals(browser,visibleBrowser)&&browser.DirectoryPath==home+"/中文😀 space"&&!browser.Listing,"reopen latest directory");
            Check(true,"reopening preserves browser and follows latest report");
            browser.Navigate(home);await Wait(()=>!browser.Listing,"manual before race");
            browser.FollowsTerminalDirectory=true;Check(browser.Listing,"automatic listing is in flight before manual replacement");
            browser.Navigate(home);await Wait(()=>browser.DirectoryPath==home&&!browser.Listing,"manual wins listing race");
            Check(!browser.FollowsTerminalDirectory&&browser.DirectoryPath==home,"late automatic listing cannot overwrite manual navigation");
            browser.FollowsTerminalDirectory=true;await Wait(()=>!browser.Listing,"resume before invalid directory");string previous=browser.DirectoryPath!;
            pane.SendCommand("__ion_test_pwd=$PWD; PWD=/ion-p4-missing-directory");
            await Wait(()=>session.RemoteDirectory.Current.Path=="/ion-p4-missing-directory"&&browser.LastFailedDirectory=="/ion-p4-missing-directory"&&!browser.Listing,"invalid directory reported");await Task.Delay(150);
            Check(browser.DirectoryPath==previous,"unresolvable cwd preserves previous browser directory");
            pane.SendCommand("PWD=$__ion_test_pwd");await Wait(()=>session.RemoteDirectory.Current.Path==home+"/中文😀 space","restore valid PWD");
            pane.SendCommand("ion_cwd_off");await Wait(()=>session.RemoteDirectory.Current.State=="disabled","remote hook off");
            previous=browser.DirectoryPath!;pane.SendCommand("cd ..; printf 'P4_%s\\n' OFF");await Wait(()=>pane.Snapshot().Contains("P4_OFF"),"remote continues after hook off");
            Check(session.RemoteDirectory.Current.Path==null&&browser.DirectoryPath==previous,"off stops reporting without changing shell or browser");
            if(args.Contains("--p4-manual"))
            {bridgeDialogObserver=null;paths.Log("p4-manual-ready",new{checks,credentials});pane.FocusInput();return;}
            pane.SendCommand("exit 0");await Wait(()=>pane.RemoteSSH==null&&pane.Snapshot().Contains("P4_END_LOCAL=0"),"return to local PowerShell");
            await RetireClosedFiles();await Wait(()=>SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0&&SSHSession.ActiveNativeSFTPSubsystems==0,"directory test resources released");
            Check(!shell.Files.IsEnabled&&credentials==1,"directory following never reauthenticates and exits cleanly");
            if(args.Contains("--p4-full"))await SSHDirectoryFullAcceptance(pane);
            paths.Log("p4-acceptance",new{passed=true,checks,credentials});bridgeDialogObserver=null;closeApproved=true;window.Close();
        }
        catch(Exception ex)
        {
            bridgeDialogObserver=null;if(pane!=null)File.WriteAllText(Path.Combine(paths.Data,"p4-failure-frame.txt"),pane.Snapshot());
            paths.Log("p4-acceptance",new{passed=false,checks,type=ex.GetType().Name,error=ex.Message});foreach(var workspace in Workspaces)workspace.Dispose();closeApproved=true;window.Close();
        }
    }
}
