using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    Window? native;
    Grid? nativeSurface;
    SFTPTransferWindowChrome? chrome;
    Func<SSHBrowserResult,Task>? connectRequest;
    Action? vaultRequest,windowClosed;
    bool forceClosing;
    internal Window? NativeWindow=>native;
    internal Grid Content=>body;
    internal async Task ShowWindow(Window ownerWindow,Grid themeSource,IReadOnlyDictionary<string,SolidColorBrush> brushes,Func<SSHBrowserResult,Task> connect,Action showVault,Action onClosed)
    {
        if(native!=null){native.Activate();if(!Busy)await Refresh();return;}
        connectRequest=connect;vaultRequest=showVault;windowClosed=onClosed;
        native=new Window{Title=L("SSH 主机管理","SSH host manager")};owner=WinRT.Interop.WindowNative.GetWindowHandle(native);nativeSurface=new();page.Content=null;
        chrome=new(native,ownerWindow,nativeSurface,body,L("SSH 主机管理","SSH host manager"),1000,720,780,560);ApplyTheme(themeSource,brushes);
        native.AppWindow.Closing+=(_,e)=>{if(!forceClosing&&Busy){e.Cancel=true;Cancel();Report(L("请完成当前操作或明确放弃修改后关闭。","Finish the current operation or explicitly discard edits before closing."));}};
        native.Closed+=(_,_)=>{closed=true;revision++;activityTimer.Stop();vault.LockRequested-=Locked;lifetime.Cancel();eraseDraft?.Invoke();activeDialog?.Hide();snapshot=null;external=[];list.ItemsSource=null;details.Text="";detailContent.Children.Clear();detailTitle.Text=detailSubtitle.Text="";unlock.Password="";chrome.Dispose();windowClosed?.Invoke();};
        chrome.Place();chrome.BeforeShow();native.Activate();if(body.XamlRoot==null){var loaded=new TaskCompletionSource();RoutedEventHandler? handler=null;handler=(_,_)=>{body.Loaded-=handler;loaded.TrySetResult();};body.Loaded+=handler;await loaded.Task;}page=new(){XamlRoot=body.XamlRoot,RequestedTheme=themeSource.RequestedTheme,Title=L("SSH 连接","SSH connections"),CloseButtonText=L("关闭","Close")};await Refresh();query.Focus(FocusState.Keyboard);
    }
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes){if(nativeSurface==null)return;page.RequestedTheme=source.RequestedTheme;chrome?.ApplyTheme(source,brushes);if(activeDialog!=null)activeDialog.RequestedTheme=source.RequestedTheme;}
    internal void Activate()=>native?.Activate();
    internal async Task RefreshVaultState(){if(!closed&&!Busy)await Refresh();}
    internal void CloseWindow(bool force=false){if(!force&&Busy){Cancel();Report(L("请完成当前操作或明确放弃修改后关闭。","Finish the current operation or explicitly discard edits before closing."));return;}forceClosing=force;if(force){operation?.Cancel();eraseDraft?.Invoke();activeDialog?.Hide();}native?.Close();}
    void RequestVault(){if(Busy)return;if(native!=null)vaultRequest?.Invoke();else{result=new(null,null,true);ClosePage?.Invoke();}}
    async void Connect()
    {
        if(native==null){LegacyConnect();return;}
        if(Busy||Selected is not [var row]||row.Unavailable!=null||row.RequiresKeyBinding)return;
        var expected=row.Managed?snapshot:null;busy=true;Selection();Report(L("正在准备连接，请在终端窗口完成认证；可在认证窗口取消。","Preparing connection. Complete or cancel authentication in the terminal window."));
        try{await connectRequest!(new(row,expected));if(!closed){await Refresh();Report(L("连接请求已处理，请查看终端页签的实际状态。","Connection request handled. Check its actual state in the terminal tab."));}}
        catch(Exception ex){Report(ex.Message);}finally{busy=false;if(!closed)Selection();}
    }
    async Task UnlockVault()
    {
        if(Busy||vault.IsUnlocked||!vault.Exists)return;
        var error=new TextBlock{TextWrapping=TextWrapping.Wrap};
        var content=new StackPanel{Spacing=10,Children={unlock,error}};
        var dialog=new ContentDialog{XamlRoot=page.XamlRoot,RequestedTheme=page.RequestedTheme,Title=L("解锁保险库","Unlock vault"),Content=content,PrimaryButtonText=L("解锁","Unlock"),CloseButtonText=L("取消","Cancel"),DefaultButton=ContentDialogButton.Primary};SSHFormPresentation.Unlock(dialog,unlock);activeDialog=dialog;
        dialog.PrimaryButtonClick+=async(_,args)=>
        {
            var deferral=args.GetDeferral();unlock.IsEnabled=false;dialog.IsPrimaryButtonEnabled=false;
            try{await vault.UnlockAsync(unlock.Password,token:lifetime.Token);}
            catch(OperationCanceledException){args.Cancel=true;dialog.Hide();}
            catch{args.Cancel=true;error.Text=L("解锁失败，请核对保险库密码。","Unlock failed. Check your vault password.");}
            finally{unlock.IsEnabled=true;dialog.IsPrimaryButtonEnabled=unlock.Password.Length>0;if(args.Cancel&&!closed)unlock.Focus(FocusState.Keyboard);deferral.Complete();}
        };
        try{DialogObserver?.Invoke(dialog);if(await AccessibleUI.ShowAsync(dialog)==ContentDialogResult.Primary&&!closed){await Refresh();Report(L("保险库已解锁。","Vault unlocked."));}}
        finally{unlock.Password="";content.Children.Clear();dialog.Content=null;activeDialog=null;if(!closed)Selection();}

    }
}

public partial class App
{
    SSHConnectionsPage? sshManager;
    async Task OpenSSHManager()
    {
        if(closing)return;if(sshManager!=null){sshManager.Activate();return;}if(dialogOpen)return;
        EnsureVault();var manager=new SSHConnectionsPage(root.XamlRoot,root.RequestedTheme,vault!,WinRT.Interop.WindowNative.GetWindowHandle(window),sshCatalogHomeOverride,sshCatalogSystemOverride);sshManager=manager;
        manager.ActivitySummary=row=>
        {
            int count=Workspaces.SelectMany(w=>w.Views).Count(v=>
            {
                var session=v.RemoteSSH;if(session?.Running!=true)return false;var target=session.Destination;var expected=row.Connection;
                bool sameEndpoint=target.Hostname==expected.Hostname&&target.Port==expected.Port&&(target.User.Length==0?Environment.UserName:target.User)==(expected.User.Length==0?Environment.UserName:expected.User);
                if(!sameEndpoint)return false;if(v.CatalogSource!=null)return v.CatalogSource.Id==row.Id;
                var bridge=v.RemoteFiles.Current?.Target;
                return row.Managed?(v.SSH!=null||bridge?.Source=="vault")&&v.SSHHostAlias==row.Alias:bridge?.Source=="openssh"&&string.Equals(bridge.Alias,row.Alias,StringComparison.OrdinalIgnoreCase);
            });
            return count>0?global::Ion.Platform.UILanguage.F($"{count} 个终端会话运行中",$"{count} terminal sessions running"):"";
        };
        try{await manager.ShowWindow(window,root,chromeBrushes,async selected=>{window.Activate();if(selected.Target is not{} target)return;if(target.Managed)await OpenSSH(target.Alias,expectedCatalog:selected.Catalog);else{await OpenExternalCatalog(target);if(vault!.IsUnlocked&&CurrentWorkspace?.Active is{} active&&active.CatalogSource?.Id==target.Id&&active.RemoteSSH?.Ready.IsCompletedSuccessfully==true)try{var catalog=await vault.CatalogAsync();await vault.EditCatalogAsync(catalog,d=>SSHHostEditing.OrganizeExternal(d,target,target.Title==target.Alias?"":target.Title,string.Join(",",target.Tags),target.GroupId,target.Favorite,true));}catch{}}},()=>_ = ShowVaultTools(),()=>{if(ReferenceEquals(sshManager,manager))sshManager=null;});}
        catch(Exception ex){manager.CloseWindow(true);if(ReferenceEquals(sshManager,manager))sshManager=null;ShowError(ex.Message);if(Environment.GetCommandLineArgs().Contains("--sv2-acceptance"))throw;}
    }
    Task ShowVaultTools()=>OpenVault(0);
    SSHVaultWindow? vaultWindow;
    Task ShowVaultSync()=>OpenVault(2);
    async Task OpenVault(int section)
    {
        if(closing||dialogOpen)return;EnsureVault();
        if(vaultWindow==null){var created=new SSHVaultWindow(window,vault!,paths,()=>{_ = RefreshWorkbench();if(sshManager!=null)_ = sshManager.RefreshVaultState();},()=>vaultWindow=null);vaultWindow=created;created.ApplyTheme(root,chromeBrushes);}
        await vaultWindow.Show(section);
    }
}
