using Ion.Platform;
using Ion.Platform.SSHBridge;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;

namespace Ion.App;

public partial class App
{
    async Task<SSHSession> ConnectBridgeSSH(SSHBridgeTarget target,CancellationToken token)
    {
        SSHSession? session=null;SSHCatalogSnapshot? automaticCatalog=null;
        try
        {
            target.Validate();
            if(target.Source=="auto")
            {
                var requested=target;
                target=await SSHDialog(async ct=>
                {
                    var external=SSHExternalConfig.Resolve(requested.Arguments!,sshCatalogHomeOverride,sshCatalogSystemOverride);
                    if(external.Target==null)throw new SSHConnectionFailure("configuration");
                    if(external.HasExplicitHost)return external.Target;
                    EnsureVault();
                    if(vault!.Exists&&(vault.IsUnlocked||await UnlockBridgeVault(requested.Alias,ct,true)))
                    {
                        var catalog=await vault.CatalogAsync(ct);
                        if(catalog.Entries.Any(h=>h.Alias==requested.Alias)){automaticCatalog=catalog;return new SSHBridgeTarget("vault",requested.Alias);}
                    }
                    return external.Target;
                },token).ConfigureAwait(false);
                requested.Resolved=target;
            }
            if(target.Source=="openssh")
            {
                // Re-resolve on the host: untrusted IPC cannot inject a route,
                // credentials, an alternate namespace or stale config results.
                var resolved=SSHExternalConfig.Resolve(target.Arguments!,sshCatalogHomeOverride,sshCatalogSystemOverride);
                if(resolved.Target?.Alias!=target.Alias)throw new InvalidDataException("External SSH configuration changed or is unsupported.");
                await SSHDialog(ct=>{ct.ThrowIfCancellationRequested();sshTrust??=new(paths);return Task.FromResult(true);},token).ConfigureAwait(false);
                session=new(resolved.Route,(key,ct)=>sshTrust!.VerifyAsync(key,ConfirmHostKey,ct),SSHCredentials,token);
                await session.Ready.ConfigureAwait(false);token.ThrowIfCancellationRequested();return session;
            }
            var snapshot=await SSHDialog(async ct=>
            {
                EnsureVault();
                if(!vault.Exists)throw new InvalidOperationException(L("请先在连接管理中创建保险库并保存主机。","Create a vault and save a host in connection manager first."));
                if(!vault.IsUnlocked)await UnlockBridgeVault(target.Alias,ct);
                sshTrust??=new(paths);
                return automaticCatalog==null?await vault.SnapshotAsync(ct):await vault.SnapshotForCatalogAsync(automaticCatalog,ct);
            },token).ConfigureAwait(false);
            var route=SSHRouting.Resolve(snapshot,target.Alias);
            using var connecting=CancellationTokenSource.CreateLinkedTokenSource(token);
            void Locked(){if(session?.Ready.IsCompletedSuccessfully!=true)connecting.Cancel();}
            vault!.LockRequested+=Locked;
            try
            {
                if(!vault.IsUnlocked)connecting.Cancel();
                session=new(route,(key,ct)=>sshTrust!.VerifyAsync(key,ConfirmHostKey,ct),SSHCredentials,connecting.Token);
                await session.Ready.ConfigureAwait(false);
                token.ThrowIfCancellationRequested();
                if(!snapshot.ReadOnly && vault.IsUnlocked)
                {
                    // Recent-use metadata must not tear down a successfully
                    // authenticated session if the vault locks concurrently.
                    try{await vault.EditAsync(d=>d.MarkConnected(target.Alias),token).ConfigureAwait(false);}
                    catch(Exception ex)when(ex is OperationCanceledException or InvalidOperationException or IOException){}
                }
                return session;
            }
            finally{vault.LockRequested-=Locked;}
        }
        catch(Exception ex)
        {
            session?.Dispose();
            // Do not pass raw UI/auth errors or secrets through the helper pipe.
            throw new IOException("Managed SSH connection failed or was cancelled.",ex);
        }
    }
    async Task<bool> UnlockBridgeVault(string alias,CancellationToken token,bool allowExternal=false)
    {
        var password=new PasswordBox{Header=L("保险库密码 / 恢复密钥","Vault password / recovery key"),MaxLength=4096};
        var recovery=new CheckBox{Content=L("使用恢复密钥","Use recovery key")};
        var notice=new TextBlock{TextWrapping=TextWrapping.Wrap};
        var body=new StackPanel{Spacing=10};body.Children.Add(password);body.Children.Add(recovery);body.Children.Add(notice);
        var dialog=new ContentDialog{XamlRoot=root.XamlRoot,RequestedTheme=root.RequestedTheme,Title=L("解锁以连接：","Unlock to connect: ")+SessionTitleContext.Clean(alias),Content=body,
            PrimaryButtonText=L("解锁并连接","Unlock and connect"),SecondaryButtonText=allowExternal?L("本次用 OpenSSH","OpenSSH (once)"):"",CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Primary};
        SSHFormPresentation.Unlock(dialog,password);
        dialog.PrimaryButtonClick+=async(_,args)=>
        {
            var deferral=args.GetDeferral();password.IsEnabled=false;recovery.IsEnabled=false;dialog.IsPrimaryButtonEnabled=false;dialog.IsSecondaryButtonEnabled=false;
            try
            {
                string secret=password.Password;password.Password="";
                await vault!.UnlockAsync(secret,recovery.IsChecked==true,token);
            }
            catch(OperationCanceledException){args.Cancel=true;dialog.Hide();}
            catch(Exception){args.Cancel=true;notice.Text=L("解锁失败，请核对密码或恢复密钥。","Unlock failed. Check your password or recovery key.");}
            finally{password.IsEnabled=true;recovery.IsEnabled=true;dialog.IsPrimaryButtonEnabled=password.Password.Length>0;dialog.IsSecondaryButtonEnabled=true;if(args.Cancel&&!token.IsCancellationRequested)password.Focus(FocusState.Keyboard);deferral.Complete();}
        };
        using var cancel=token.Register(()=>root.DispatcherQueue.TryEnqueue(dialog.Hide));
        try
        {
            ObserveBridgeDialog(dialog,"unlock");
            var result=await AccessibleUI.ShowAsync(dialog);if(allowExternal&&result==ContentDialogResult.Secondary)return false;
            if(result!=ContentDialogResult.Primary)throw new OperationCanceledException(token);
            token.ThrowIfCancellationRequested();
            if(!vault!.IsUnlocked)throw new OperationCanceledException(token);return true;
        }
        finally{password.Password="";}
    }
    // Only the explicit fresh-data/loopback acceptance flow assigns an observer;
    // it drives the real dialog's controls, never substitutes trust/auth results.
    Action<ContentDialog,string>? bridgeDialogObserver=null;
    void ObserveBridgeDialog(ContentDialog dialog,string kind)=>bridgeDialogObserver?.Invoke(dialog,kind);
}
