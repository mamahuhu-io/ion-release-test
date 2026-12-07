using Ion.Platform;
using Ion.Platform.SSHBridge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Automation.Peers;
using Microsoft.UI.Xaml.Automation.Provider;
using System.Net.Sockets;
namespace Ion.App;
sealed partial class TerminalView
{
    internal Task<SSHSession> NoticeProbe(Task<SSHSession> task)=>ConnectWithNotice(new("vault","PUBLIC-late"),CancellationToken.None,(_,_)=>task);
}
sealed partial class SSHConnectionsPage
{
    internal async Task<int> CheckHostEditor(Func<UIElement,string,Task> capture)
    {
        int checks=0;Exception? failure=null;void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var c in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return c;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(20);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(30);}if(!ready())throw new Exception("Host editor UI timeout");}
        void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        DialogObserver=d=>d.Opened+=async(_,_)=>
        {
            try
            {
                await Wait(()=>Find<Button>(d).Any(b=>b.Name=="PrimaryButton"));TextBox Field(string title)=>Find<TextBox>(d).Single(t=>t.Header as string==title);
                Check(d.Content is ContentControl{Tag:"ssh-host-editor"},"editor uses bounded content and fixed dialog actions");Check(!d.IsPrimaryButtonEnabled,"empty form cannot save");Check(Find<Expander>(d).Count()==2&&Find<Expander>(d).All(e=>!e.IsExpanded),"optional organization and advanced sections collapsed");Check(!Find<CheckBox>(d).Any(c=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(c).StartsWith("Clear saved")),"new form has no clear-existing-credential controls");
                await capture(d,"ssh-host-new.png");Field("Alias").Text="EDITOR";Field("Hostname").Text="editor.invalid";Field("Port").Text="bad";await Wait(()=>Find<TextBlock>(d).Any(t=>t.Text.Contains("Port must")));Check(!d.IsPrimaryButtonEnabled,"invalid port disables save with inline feedback");Check(!Find<TextBlock>(d).Any(t=>t.Text.Contains("previous credentials")||t.Text.Contains("Connection context changed")),"new form never warns about old credentials");
                Field("Port").Text="22";Find<ComboBox>(d).Single(c=>c.Header as string=="Authentication").SelectedIndex=1;await Wait(()=>Find<CheckBox>(d).Any(c=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(c)=="Save login password in vault"));var remember=Find<CheckBox>(d).Single(c=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(c)=="Save login password in vault");Check(remember.IsChecked!=true&&Find<PasswordBox>(d).All(p=>p.Visibility!=Visibility.Visible),"password authentication defaults to prompt without storage");remember.IsChecked=true;await Wait(()=>Find<PasswordBox>(d).Any(p=>p.Visibility==Visibility.Visible));var secret=Find<PasswordBox>(d).Single(p=>p.Visibility==Visibility.Visible);Check(!d.IsPrimaryButtonEnabled,"saving a new password requires an entered value");secret.Password="PUBLIC-EDITOR-PASSWORD";await Wait(()=>d.IsPrimaryButtonEnabled);var consent=Find<CheckBox>(d).Single(c=>Microsoft.UI.Xaml.Automation.AutomationProperties.GetName(c)=="Allow this saved credential in encrypted cloud sync");consent.IsChecked=true;Field("Hostname").Text="editor2.invalid";Check(consent.IsChecked!=true&&secret.Password=="PUBLIC-EDITOR-PASSWORD","new target change resets cloud consent without inventing old credentials");await capture(d,"ssh-host-password.png");Click(Find<Button>(d).First(b=>b.Name=="PrimaryButton"));
            }
            catch(Exception ex){failure=ex;eraseDraft?.Invoke();d.Hide();}
        };
        await EditHost(null);if(failure!=null)throw failure;DialogObserver=null;var host=(await vault.SnapshotAsync()).Hosts.Single(h=>h.Connection.Alias=="EDITOR");Check(host.Password=="PUBLIC-EDITOR-PASSWORD"&&host.SyncCredentials!=true,"editor stores only explicitly chosen local credential");return checks;
    }
}
public partial class App
{
    async Task CaptureSSHExperience(UIElement element,string name)
    {
        await Task.Delay(150);var bitmap=new Microsoft.UI.Xaml.Media.Imaging.RenderTargetBitmap();await bitmap.RenderAsync(element);var pixels=await bitmap.GetPixelsAsync();byte[] bytes=new byte[checked((int)pixels.Length)];using(var reader=Windows.Storage.Streams.DataReader.FromBuffer(pixels))reader.ReadBytes(bytes);var folder=await Windows.Storage.StorageFolder.GetFolderFromPathAsync(paths.Data);var file=await folder.CreateFileAsync(name,Windows.Storage.CreationCollisionOption.ReplaceExisting);using var stream=await file.OpenAsync(Windows.Storage.FileAccessMode.ReadWrite);var encoder=await Windows.Graphics.Imaging.BitmapEncoder.CreateAsync(Windows.Graphics.Imaging.BitmapEncoder.PngEncoderId,stream);encoder.SetPixelData(Windows.Graphics.Imaging.BitmapPixelFormat.Bgra8,Windows.Graphics.Imaging.BitmapAlphaMode.Premultiplied,(uint)bitmap.PixelWidth,(uint)bitmap.PixelHeight,96,96,bytes);await encoder.FlushAsync();
    }
    async Task SSHExperienceAcceptance()
    {
        int checks=0;Exception? failure=null;bool cancelUnlock=false;int unlocks=0;
        void Check(bool ok,string name){if(!ok)throw new Exception(name);checks++;paths.Log("ssh-experience-check",new{name});}
        static IEnumerable<T> Find<T>(DependencyObject node)where T:DependencyObject{if(node is T t)yield return t;for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)foreach(var c in Find<T>(VisualTreeHelper.GetChild(node,i)))yield return c;}
        async Task Wait(Func<bool> ready){var until=DateTime.UtcNow.AddSeconds(40);while(!ready()&&DateTime.UtcNow<until){if(failure!=null)throw failure;await Task.Delay(40);}if(!ready())throw new Exception("SSH experience UI timeout");}
        void Click(Button b)=>((IInvokeProvider)new ButtonAutomationPeer(b).GetPattern(PatternInterface.Invoke)).Invoke();
        try
        {
            string[] args=Environment.GetCommandLineArgs();int index=Array.IndexOf(args,"--experience-fingerprint");if(index<0||index+1>=args.Length)throw new Exception("Explicit fixture fingerprint required");string fingerprint=args[index+1];ApplyAndSave(Capture() with{Language="en-US"});UILanguage.Current="en-US";
            await Wait(()=>CurrentWorkspace?.Active.Rendered==true&&CurrentWorkspace.Active.Snapshot().Contains("PS "));EnsureVault();vault!.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,new VaultSyncFixtureTransport());using var peer=new SSHVaultService(new AppPaths(Path.Combine(paths.Data,"sync-peer")));peer.SyncClientFactory=(p,pw)=>new WebDAVClient(p,pw,new VaultSyncFixtureTransport());await peer.CreateAsync("PUBLIC-SSH-UX-VAULT");await peer.EditAsync(d=>d.Upsert(new(){Connection=new(){Alias="A3",Hostname="127.0.0.1",Port=22324,User="fixture"},Authentication="password"}));var profile=new WebDAVProfile(Guid.NewGuid(),"https://127.0.0.1/","fixture","/ssh-ux-"+Guid.NewGuid().ToString("N")+"/","development");using(var target=await peer.ReviewSyncTargetAsync(profile,"synthetic-password"))await peer.ApplySyncTargetAsync(target,true);await peer.EnableSyncAsync();await peer.SynchronizeAsync();using(var target=await vault.ReviewSyncTargetAsync(profile with{Id=Guid.NewGuid()},"synthetic-password"))await vault.ApplySyncTargetAsync(target,true);using(var join=await vault.PreviewSyncJoinAsync("PUBLIC-SSH-UX-VAULT"))await vault.ConfirmSyncJoinAsync(join);await vault.DisableSyncAsync();Check((await vault.CatalogAsync()).Entries.Single().Alias=="A3","A3 arrives through actual WebDAV join");
            bridgeDialogObserver = (dialog, kind) => dialog.Opened += async (_, _) =>
            {
                try
                {
                    await Wait(() => Find<Button>(dialog).Any(b => b.Name == "PrimaryButton"));
                    if (kind == "unlock")
                    {
                        unlocks++;
                        Check(dialog.SecondaryButtonText.Length > 0, "automatic locked alias offers explicit OpenSSH alternative");
                        if (cancelUnlock)
                        {
                            cancelUnlock = false;
                            dialog.Hide();
                            return;
                        }
                        var input = Find<PasswordBox>(dialog).First();
                        input.Password = "PUBLIC-SSH-UX-VAULT";
                        await SSHFormKeyboard.SubmitDefault(window, input, dialog);
                        return;
                    }
                    if (kind == "host-key")
                        Check(Find<TextBlock>(dialog).Any(t => t.Text.Contains(fingerprint)), "host-key prompt matches pinned public fixture");
                    else if (kind == "credentials")
                        foreach (var secret in Find<PasswordBox>(dialog)) secret.Password = "PUBLIC-SFTP-FIXTURE";
                    else throw new Exception("Unexpected dialog " + kind);
                    Click(Find<Button>(dialog).First(b => b.Name == "PrimaryButton"));
                }
                catch (Exception ex)
                {
                    failure = ex;
                    dialog.Hide();
                }
            };
            var firstWorkspace=CurrentWorkspace!;var origin=firstWorkspace.Active;var firstTab=(TabViewItem)tabs.SelectedItem;await vault.LockAsync();origin.SendCommand("ssh A3; Write-Host ('SSHUX_'+'FIRST='+$LASTEXITCODE)");await Wait(()=>origin.RemoteFiles.Current?.Session.Ready.IsCompletedSuccessfully==true);Check(origin.RemoteFiles.Current is{Target.Source:"vault",Target.Alias:"A3"}&&unlocks==1,"plain ssh selects synchronized vault alias after unlock");var session=origin.RemoteSSH!;string file=Path.Combine(paths.Data,"PUBLIC-A3-download.txt");var transfer=await session.TransferFileAsync(false,file,"/readme.txt",paths.Data);await transfer.Result;Check(File.ReadAllText(file)=="PUBLIC SFTP FIXTURE","automatic vault SSH shares working SFTP");await Wait(()=>origin.Snapshot().Contains("Source: saved vault host"));Check(true,"terminal identifies selected vault source once");origin.StopSSH();await Wait(()=>origin.RemoteFiles.Current==null&&origin.Snapshot().Contains("SSHUX_FIRST="));
            NewTab();var secondTab=(TabViewItem)tabs.SelectedItem;var secondWorkspace=CurrentWorkspace!;var other=secondWorkspace.Active;await Wait(()=>other.Rendered&&other.Snapshot().Contains("PS "));await vault.LockAsync();cancelUnlock=true;origin.SendCommand("ssh A3; Write-Host ('SSHUX_'+'CANCEL='+$LASTEXITCODE)");await Wait(()=>origin.ConnectionNotice.IsOpen&&origin.Snapshot().Contains("SSHUX_CANCEL="));Check(ReferenceEquals(tabs.SelectedItem,secondTab)&&!other.ConnectionNotice.IsOpen&&!shell.Message.IsOpen,"background connection cancellation stays on origin tab without global banner or tab switch");Check(origin.RemoteFiles.Current==null&&!vault.IsUnlocked,"cancelled unlock never falls back to DNS or another source");
            origin.ReportConnectionError(new SocketException((int)SocketError.HostNotFound),"A3");paths.Log("ssh-experience-notice",new{origin.ConnectionNotice.Title,origin.ConnectionNotice.Message});Check(origin.ConnectionNotice.Title=="SSH connection failed"&&origin.ConnectionNotice.Message.Contains("Could not resolve")&&!origin.ConnectionNotice.Message.Contains("不知道"),"English application renders its own DNS failure text");var initial=settings;origin.ApplySettings(settings with{Language="zh-CN"});Check(origin.ConnectionNotice.Title=="SSH 连接失败","existing notice follows language changes");origin.ApplySettings(initial);Check(origin.ConnectionNotice.Title=="SSH connection failed","notice returns to English");tabs.SelectedItem=firstTab;await CaptureSyncPreview(window,"ssh-origin-notice.png");tabs.SelectedItem=secondTab;Check(!other.ConnectionNotice.IsOpen&&!shell.Message.IsOpen,"other tab has no connection banner");
            await vault.UnlockAsync("PUBLIC-SSH-UX-VAULT");string config=Path.Combine(paths.Data,"external-home",".ssh","config");Directory.CreateDirectory(Path.GetDirectoryName(config)!);File.WriteAllText(config,"Host A3\n HostName 127.0.0.1\n User fixture\n Port 22324\n PreferredAuthentications password\n");other.SendCommand("ssh A3; Write-Host ('SSHUX_'+'EXTERNAL='+$LASTEXITCODE)");await Wait(()=>other.RemoteFiles.Current?.Session.Ready.IsCompletedSuccessfully==true);Check(other.RemoteFiles.Current is{Target.Source:"openssh",Target.Alias:"A3"},"explicit external A3 retains priority over same-name vault host");await Wait(()=>other.Snapshot().Contains("Source: OpenSSH configuration"));Check(true,"terminal identifies external source for same-name host");other.StopSSH();await Wait(()=>other.RemoteFiles.Current==null&&other.Snapshot().Contains("SSHUX_EXTERNAL="));Check(File.ReadAllText(config).Contains("HostName 127.0.0.1"),"source selection never rewrites external config");
            secondWorkspace.Add(settings.Profile(settings.DefaultProfile));var transient=secondWorkspace.Active;await Wait(()=>transient.Rendered);var pending=new TaskCompletionSource<SSHSession>(TaskCreationOptions.RunContinuationsAsynchronously);var late=transient.NoticeProbe(pending.Task);secondWorkspace.ClosePane(transient);pending.SetException(new SocketException((int)SocketError.ConnectionRefused));try{await late;}catch(SocketException){}await Task.Delay(100);Check(!other.ConnectionNotice.IsOpen&&!shell.Message.IsOpen,"closed pane suppresses late connection failure");
            await ShowSSH();var manager=sshManager!;checks+=await manager.CheckHostEditor(CaptureSSHExperience);manager.CloseWindow(true);await Wait(()=>sshManager==null);Check((await vault.CatalogAsync()).Entries.Any(h=>h.Alias=="EDITOR"&&h.HasPassword),"saved host exposes credential presence only");
            bridgeDialogObserver=null;var sessions=Workspaces.SelectMany(w=>w.Sessions).Distinct().ToArray();await RetireFileSessions(sessions);foreach(var s in sessions)s.Dispose();await Task.WhenAll(sessions.Select(s=>s.Completion));Check(SSHSession.ActiveNativeSessions==0&&SSHSession.ActiveNativeSFTPHandles==0,"SSH experience test releases remote resources");paths.Log("ssh-experience-acceptance",new{passed=true,checks});closeApproved=true;window.Close();
        }
        catch(Exception ex){bridgeDialogObserver=null;sshManager?.CloseWindow(true);paths.Log("ssh-experience-acceptance",new{passed=false,checks,error=ex.ToString()});closeApproved=true;window.Close();}
    }
}
