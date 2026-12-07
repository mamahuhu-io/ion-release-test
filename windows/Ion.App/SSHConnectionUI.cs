using static Ion.Platform.UILanguage;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml.Automation;
namespace Ion.App;

public partial class App
{
    readonly SemaphoreSlim sshDialogs = new(1);
    Task<T> SSHDialog<T>(Func<CancellationToken,Task<T>> action,CancellationToken token)
    {
        var completion=new TaskCompletionSource<T>(TaskCreationOptions.RunContinuationsAsynchronously);
        if(!root.DispatcherQueue.TryEnqueue(async () =>
        {
            bool acquired=false,ownsDialog=false;
            try
            {
                await sshDialogs.WaitAsync(token); acquired=true;
                while(dialogOpen) await Task.Delay(50,token);
                token.ThrowIfCancellationRequested(); if(closing) throw new OperationCanceledException();
                dialogOpen=true; ownsDialog=true; completion.TrySetResult(await action(token));
            }
            catch(OperationCanceledException) { completion.TrySetCanceled(); }
            catch(Exception ex) { completion.TrySetException(ex); }
            finally { if(ownsDialog) dialogOpen=false; if(acquired) sshDialogs.Release(); }
        })) completion.TrySetCanceled();
        return completion.Task.WaitAsync(token);
    }
    Task<bool> ConfirmHostKey(SSHTrustChallenge challenge,CancellationToken token) => SSHDialog(async ct =>
    {
        bool changed=challenge.PreviousFingerprint!=null;
        var text=new TextBlock { TextWrapping=TextWrapping.Wrap, Text=$"{challenge.Key.Hostname}:{challenge.Key.Port}\n{challenge.Key.Algorithm}\n{challenge.Key.Fingerprint}\n"+(changed ? L("原指纹 / Previous: ","Previous fingerprint: ")+challenge.PreviousFingerprint+L("\n主机密钥已变化。请通过可信渠道核对；确认后才替换本机信任。","\nHost key changed. Verify through a trusted channel before replacing local trust.") : L("首次连接。请通过可信渠道核对指纹，确认后才保存本机信任。","First connection. Verify the fingerprint through a trusted channel before saving local trust.")) };
        var d=new ContentDialog { XamlRoot=root.XamlRoot,RequestedTheme=root.RequestedTheme,Title=changed?L("主机密钥变化 / Host key changed","Host key changed"):L("首次主机密钥 / New host key","New host key"),Content=text,PrimaryButtonText=changed?L("确认替换并信任","Confirm replacement and trust"):L("核对后信任并保存","Verify, trust and save"),CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Close };
        using var registration=ct.Register(()=>root.DispatcherQueue.TryEnqueue(()=>d.Hide()));
        ObserveBridgeDialog(d,"host-key");
        return await d.ShowAsync()==ContentDialogResult.Primary && !ct.IsCancellationRequested;
    },token);
    Task<string[]?> SSHCredentials(SSHChallenge challenge,CancellationToken token) => SSHDialog<string[]?>(async ct =>
    {
        var stack=new StackPanel { Spacing=8,MinWidth=360 };
        stack.Children.Add(new TextBlock { Text=challenge.Title+"\n"+challenge.Instruction,TextWrapping=TextWrapping.Wrap });
        var fields=new List<Control>();
        for(int i=0;i<challenge.Prompts.Length;i++) { Control box=challenge.Echo[i] ? new TextBox { Header=challenge.Prompts[i],MaxLength=4096 } : new PasswordBox { Header=challenge.Prompts[i],MaxLength=4096 }; fields.Add(box); stack.Children.Add(box); }
        var d=new ContentDialog { XamlRoot=root.XamlRoot,RequestedTheme=root.RequestedTheme,Title=L("SSH 认证（本次使用，不保存）","SSH authentication (this connection only; not saved)"),Content=new ScrollViewer {Content=stack,MaxHeight=350},PrimaryButtonText=L("继续","Continue"),CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Close };
        using var registration=ct.Register(()=>root.DispatcherQueue.TryEnqueue(()=>d.Hide()));
        ObserveBridgeDialog(d,"credentials");
        try { if(await d.ShowAsync()!=ContentDialogResult.Primary || ct.IsCancellationRequested) return null; return fields.Select(c=>c is PasswordBox p?p.Password:((TextBox)c).Text).ToArray(); }
        finally { foreach(var c in fields) if(c is PasswordBox p) p.Password=""; else ((TextBox)c).Text=""; }
    },token);
    async Task OpenSSH(string alias,WorkspaceView? append=null,SSHCatalogSnapshot? expectedCatalog=null)
    {
        SSHSession? session=null;TerminalView? origin=append?.Active??CurrentWorkspace?.Active;
        try
        {
            if(append==null && tabs.TabItems.Count>=12 || append!=null && append.Count>=4) throw new InvalidOperationException(L("已达到标签或窗格上限。 ","Tab or pane limit reached. "));
            if(vault==null || !vault.IsUnlocked) throw new InvalidOperationException(L("先打开 SSH 与保险库并解锁。 ","Open SSH vault and unlock first. "));
            var snapshot=expectedCatalog==null?await vault.SnapshotAsync():await vault.SnapshotForCatalogAsync(expectedCatalog); var route=SSHRouting.Resolve(snapshot,alias); var target=route[^1]; sshTrust??=new SSHTrustStore(paths);
            using var connecting=new CancellationTokenSource();
            SSHSession? connectingSession=null;
            void OnLock() { if(connectingSession==null || !connectingSession.Ready.IsCompletedSuccessfully) connecting.Cancel(); }
            vault.LockRequested+=OnLock;
            try
            {
                session=new SSHSession(route,(key,ct)=>sshTrust.VerifyAsync(key,ConfirmHostKey,ct),SSHCredentials,connecting.Token); connectingSession=session;
                if(append!=null){append.AddRemote(target,session);origin=append.Active;}
                else
                {
                    if(tabs.TabItems.Count>=12) throw new InvalidOperationException(L("最多 12 个标签。 ","At most 12 tabs. "));
                    var workspace=new WorkspaceView(target,session,settings,paths,ConnectBridgeSSH) {CommandRequested=DispatchCommand}; workspace.Changed+=WorkspaceChanged;workspace.TitleChanged+=QueueTitleRefresh;
                    origin=workspace.Active;var item=new TabViewItem {Header=workspace.Title,Tag=workspace,HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch,IsClosable=true}; ConfigureTabMenu(item);tabs.TabItems.Add(item); tabs.SelectedItem=item;
                }
                FocusSelected(); await session.Ready;
                if(!snapshot.ReadOnly && vault.IsUnlocked) await vault.EditAsync(d=>d.MarkConnected(alias));
            }
            finally { vault.LockRequested-=OnLock; }
        }
        catch(Exception ex) { if(session!=null && !session.Ready.IsCompletedSuccessfully) session.Dispose(); origin?.ReportConnectionError(ex,alias); }
    }
}
