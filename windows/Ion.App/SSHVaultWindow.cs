using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHVaultWindow
{
    readonly Window window=new(){Title=L("保险库","Vault")};
    readonly Grid surface=new(),body=new(){Padding=new Thickness(14),RowSpacing=10},layout=new(){ColumnSpacing=18};
    readonly ListView navigation=new(){ItemsSource=new[]{L("概览","Overview"),L("安全","Security"),L("同步","Sync"),L("备份与恢复","Backup & restore")},SelectionMode=ListViewSelectionMode.Single,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly ComboBox compact=new(){HorizontalAlignment=HorizontalAlignment.Stretch};
    readonly ContentControl host=new(){HorizontalContentAlignment=HorizontalAlignment.Stretch,VerticalContentAlignment=VerticalAlignment.Stretch};
    readonly TextBlock notice=new(){TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true};
    readonly ProgressRing progress=new(){Width=18,Height=18,Visibility=Visibility.Collapsed};
    readonly SFTPTransferWindowChrome chrome;
    readonly SSHVaultService vault;readonly AppPaths paths;readonly Action closedCallback,changed;
    readonly CancellationTokenSource lifetime=new();CancellationTokenSource? operation;
    bool closed,busy,presenting,navigating,forceClose,recoveryLost;
    int section,revision;StackPanel? activeFlowPanel;
    SSHCatalogSnapshot? catalog;VaultSyncStatus? sync;
    string? flow,recoveryKey,backupPath;int step;
    SSHVaultSecurityReview? securityReview;SSHRestorePreview? restorePreview;
    readonly PasswordBox secret=new(){Header=L("保险库密码","Vault password"),MaxLength=4096},newPassword=new(){Header=L("新密码（至少 12 个字符）","New password (at least 12 characters)"),MaxLength=4096},confirmation=new(){Header=L("确认新密码","Confirm new password"),MaxLength=4096};
    readonly CheckBox recoveryMode=new(){Content=L("改用恢复密钥验证备份","Use recovery key to validate backup")},reviewed=new(){Content=L("已核对本次操作","I reviewed this operation")},savedRecovery=new(){Content=L("已在设备之外安全保存恢复密钥","I saved the recovery key safely outside this device")};
    readonly TextBox recoveryText=new(){Header=L("恢复密钥","Recovery key"),IsSpellCheckEnabled=false,IsReadOnly=true,TextWrapping=TextWrapping.Wrap,AcceptsReturn=true};
    internal Window NativeWindow=>window;
    internal bool BlocksAppClose=>busy||presenting||recoveryKey!=null||HasDraft;
    internal bool BlocksAutomaticSync=>busy||flow!=null||presenting||syncError!=null;
    bool HasDraft=>SyncDraft||flow!=null&&!IsSyncFlow&&step<2&&(secret.Password.Length>0||newPassword.Password.Length>0||confirmation.Password.Length>0||backupPath!=null||step>0);
    int FlowSection=>IsSyncFlow?2:flow is "password" or "recover" or "renew"?1:flow=="restore"?3:0;
    public SSHVaultWindow(Window owner,SSHVaultService vault,AppPaths paths,Action onChanged,Action onClosed)
    {
        this.vault=vault;this.paths=paths;changed=onChanged;closedCallback=onClosed;
        body.RowDefinitions.Add(new());body.RowDefinitions.Add(new(){Height=GridLength.Auto});layout.ColumnDefinitions.Add(new(){Width=new GridLength(150)});layout.ColumnDefinitions.Add(new());layout.RowDefinitions.Add(new(){Height=GridLength.Auto});layout.RowDefinitions.Add(new());
        compact.ItemsSource=navigation.ItemsSource;Grid.SetColumnSpan(compact,2);layout.Children.Add(compact);Grid.SetRow(navigation,1);layout.Children.Add(navigation);Grid.SetColumn(host,1);Grid.SetRow(host,1);layout.Children.Add(host);body.Children.Add(layout);
        var status=new Grid{ColumnSpacing=10};status.ColumnDefinitions.Add(new(){Width=GridLength.Auto});status.ColumnDefinitions.Add(new());status.ColumnDefinitions.Add(new(){Width=GridLength.Auto});Grid.SetColumn(cancelOperation,2);status.Children.Add(cancelOperation);status.Children.Add(progress);Grid.SetColumn(notice,1);status.Children.Add(new ScrollViewer{Content=notice,MaxHeight=90,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled});Grid.SetColumn(status.Children[2] as FrameworkElement,1);Grid.SetRow(status,1);body.Children.Add(status);notice.RegisterPropertyChangedCallback(TextBlock.TextProperty,(_,_)=>status.Visibility=busy||notice.Text.Length>0?Visibility.Visible:Visibility.Collapsed);status.Visibility=Visibility.Collapsed;
        navigation.SelectionChanged+=(_,_)=>SelectSection(navigation.SelectedIndex);compact.SelectionChanged+=(_,_)=>SelectSection(compact.SelectedIndex);
        layout.SizeChanged+=(_,_)=>{bool narrow=layout.ActualWidth<650;compact.Visibility=narrow?Visibility.Visible:Visibility.Collapsed;navigation.Visibility=narrow?Visibility.Collapsed:Visibility.Visible;layout.ColumnDefinitions[0].Width=new GridLength(narrow?0:150);layout.ColumnSpacing=narrow?0:18;Grid.SetColumn(host,narrow?0:1);Grid.SetColumnSpan(host,narrow?2:1);};
        body.KeyDown+=(_,_)=>vault.Touch();body.PointerPressed+=(_,_)=>vault.Touch();vault.LockRequested+=Locked;
        recoveryMode.Checked+=(_,_)=>{if(flow!="restore")return;InvalidateRestore();secret.Header=L("恢复密钥","Recovery key");secret.Password="";};recoveryMode.Unchecked+=(_,_)=>{if(flow!="restore")return;InvalidateRestore();secret.Header=L("该备份的保险库密码","Vault password for this backup");secret.Password="";};
        secret.Loaded+=(_,_)=>{if(flow=="unlock"&&!busy&&!presenting)secret.Focus(FocusState.Keyboard);};
        secret.PasswordChanged+=(_,_)=>{if(flow=="unlock"&&activeFlowPanel!=null)foreach(var b in SSHFormPresentation.Find<Button>(activeFlowPanel).Where(b=>b.Content as string==L("解锁","Unlock")))b.IsEnabled=secret.Password.Length>0&&!busy&&!presenting;};
        secret.KeyDown+=async(_,e)=>{if(flow=="unlock"&&e.Key==Windows.System.VirtualKey.Enter){e.Handled=true;if(secret.Password.Length>0&&!busy&&!presenting)await ReviewFlow();}};
        InitializeSyncUI();
        chrome=new(window,owner,surface,body,L("保险库","Vault"),760,640,620,520);
        window.AppWindow.Closing+=(sender,e)=>{if(!forceClose&&BlocksAppClose){e.Cancel=true;_ = RequestClose();}};
        window.Activated+=(_,e)=>{if(e.WindowActivationState!=WindowActivationState.Deactivated&&!closed&&!busy&&!presenting&&flow==null)_ = Refresh();};
        window.Closed+=(_,_)=>{closed=true;revision++;vault.LockRequested-=Locked;lifetime.Cancel();operation?.Cancel();ClearFlow();chrome.Dispose();catalog=null;sync=null;closedCallback();};
        AccessibleUI.Status(notice,L("保险库操作结果","Vault operation result"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(navigation,L("保险库分区","Vault sections"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(compact,L("保险库分区","Vault sections"));SelectSection(0);
    }
    internal async Task Show(int selected=0){chrome.Place();chrome.BeforeShow();window.Activate();SelectSection(selected);await Refresh();}
    internal void ApplyTheme(Grid source,IReadOnlyDictionary<string,SolidColorBrush> brushes)=>chrome.ApplyTheme(source,brushes);
    void Report(string text){if(!closed)notice.Text=text;}
    void SelectSection(int value)
    {
        if(value<0||value>3||navigating)return;if(recoveryKey!=null&&value!=FlowSection){Report(L("请先保存并确认恢复密钥。","Save and confirm the recovery key first."));value=FlowSection;}navigating=true;section=value;navigation.SelectedIndex=compact.SelectedIndex=value;navigating=false;Render();
    }
    async Task Refresh()
    {
        int stamp=++revision;try{SSHCatalogSnapshot? next=null;VaultSyncStatus? status=null;if(vault.IsUnlocked)next=await vault.CatalogAsync(lifetime.Token);if(!vault.Exists||vault.IsUnlocked)status=await vault.SyncStatusAsync(lifetime.Token);var deleted=vault.IsUnlocked?await vault.DeletedSyncEntriesAsync(lifetime.Token):Array.Empty<SyncDeletedItem>();if(closed||stamp!=revision)return;catalog=vault.IsUnlocked?next:null;sync=!vault.Exists||vault.IsUnlocked?status:null;syncDeleted=vault.IsUnlocked?deleted:[];Render();}catch(OperationCanceledException){}catch(Exception ex){Report(ex.Message);}
    }
    void Locked()=>body.DispatcherQueue.TryEnqueue(()=>{if(closed)return;revision++;operation?.Cancel();recoveryLost|=recoveryKey!=null;ClearFlow();catalog=null;sync=null;syncDeleted=[];syncError=null;Report(L("保险库已锁定，敏感输入及恢复预览已清除。现有连接保持运行。","Vault locked. Sensitive inputs and restore previews cleared. Existing connections continue."));Render();});
    async Task Run(Func<CancellationToken,Task> action,string success)
    {
        if(busy||closed)return;busy=true;operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);progress.IsActive=true;progress.Visibility=Visibility.Visible;cancelOperation.Visibility=Visibility.Visible;Report(L("处理中…","Working…"));Render();
        try{await action(operation.Token);if(!closed){await Refresh();if(success.Length>0)Report(success);changed();}}
        catch(OperationCanceledException){Report(L("操作已取消。已提交的结果及待同步状态保留，请核对当前状态。","Operation cancelled. Committed results and pending sync state are retained; check the current state."));}
        catch(Exception ex){Report(ex is System.Security.Cryptography.CryptographicException?L("密码或恢复密钥不正确，或备份完整性校验失败。","Incorrect password/recovery key, or backup integrity validation failed."):ex.Message);}
        finally{operation.Dispose();operation=null;busy=false;progress.IsActive=false;progress.Visibility=Visibility.Collapsed;cancelOperation.Visibility=Visibility.Collapsed;if(!closed){await Refresh();Render();}}
    }
    Button Action(string title,Func<Task> action,bool enabled=true,bool primary=false)
    {
        var button=new Button{Content=title,IsEnabled=enabled&&!busy&&!presenting};if(primary)button.Style=(Style)Application.Current.Resources["AccentButtonStyle"];button.Click+=async(_,_)=>{try{await action();}catch(Exception ex){Report(ex.Message);}};return button;
    }
    static TextBlock Text(string value,bool secondary=false)=>new(){Text=value,TextWrapping=TextWrapping.Wrap,Opacity=secondary?.7:1};
    static void Put(Panel panel,params FrameworkElement[] controls){foreach(var c in controls){if(c.Parent is Panel parent)parent.Children.Remove(c);else if(c.Parent is ContentControl content)content.Content=null;panel.Children.Add(c);}}
    static FlowPanel Buttons(params Button[] buttons){var panel=new FlowPanel{Spacing=8};foreach(var b in buttons)panel.Children.Add(b);return panel;}
    void Row(StackPanel panel,string title,string detail,Button? action=null)
    {
        var grid=new Grid{ColumnSpacing=10,Padding=new Thickness(0,12,0,12)};grid.ColumnDefinitions.Add(new());grid.ColumnDefinitions.Add(new(){Width=GridLength.Auto});var labels=new StackPanel{Spacing=4};labels.Children.Add(Text(title));labels.Children.Add(Text(detail,true));grid.Children.Add(labels);if(action!=null){Grid.SetColumn(action,1);grid.Children.Add(action);}panel.Children.Add(grid);
    }
    void Render()
    {
        if(closed)return;if(activeFlowPanel!=null){activeFlowPanel.Children.Clear();activeFlowPanel=null;}host.Content=null;
        if(flow!=null&&section==FlowSection){host.Content=IsSyncFlow?BuildSyncFlow():BuildFlow();return;}
        var panel=new StackPanel{Spacing=12};panel.Children.Add(new TextBlock{Text=new[]{L("保险库","Vault"),L("安全","Security"),L("同步","Sync"),L("备份与恢复","Backup & restore")}[section],FontSize=23,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});
        if(flow!=null)panel.Children.Add(Buttons(Action(L("继续未完成流程","Continue unfinished operation"),()=>{SelectSection(FlowSection);return Task.CompletedTask;}),Action(L("取消此流程…","Cancel this operation…"),CancelFlow)));
        if(section==2){BuildSyncOverview(panel);host.Content=new ScrollViewer{Content=panel,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(4,2,8,8)};AccessibleUI.Prepare(panel);return;}
        if(!vault.Exists)
        {
            panel.Children.Add(Text(L("加密保存 SSH 主机与凭据，或恢复其他设备的保险库。现有外部 SSH 配置保持原样。","Encrypt SSH hosts and credentials, or restore a vault from another device. External SSH configuration is unchanged."),true));panel.Children.Add(Buttons(Action(L("创建保险库…","Create vault…"),()=>StartFlow("create"),primary:true),Action(L("从备份恢复…","Restore backup…"),()=>StartFlow("restore")),Action(L("加入已有云库…","Join existing cloud vault…"),OpenSync)));
        }
        else if(!vault.IsUnlocked)
        {
            panel.Children.Add(Text(L("保险库已锁定。解锁后管理加密主机、安全设置和同步。","The vault is locked. Unlock to manage hosts, security and sync."),true));if(recoveryLost)panel.Children.Add(Text(L("恢复密钥尚未确认保存；解锁后可在安全页重新生成。","The recovery key was not confirmed saved. Unlock to generate a new one in Security.")));panel.Children.Add(Buttons(Action(L("使用密码解锁","Unlock with password"),()=>StartFlow("unlock"),primary:true),Action(L("使用恢复密钥重设密码…","Reset password with recovery key…"),()=>StartFlow("recover"))));
        }
        else if(section==0)
        {
            panel.Children.Add(Text(global::Ion.Platform.UILanguage.F($"本机加密保存 {catalog?.Entries.Length??0} 台主机、{catalog?.Groups.Length??0} 个分组。",$"{catalog?.Entries.Length??0} hosts and {catalog?.Groups.Length??0} groups are encrypted on this device."),true));if(catalog?.ReadOnly==true)panel.Children.Add(Text(L("此库关联未支持的后端，目前只读，可导出加密备份。","This vault links to an unsupported backend and is read-only. Export an encrypted backup to preserve it.")));
            Row(panel,L("保险库已解锁","Vault unlocked"),L("锁定不会断开已建立的 SSH / SFTP 会话。","Locking does not disconnect established SSH / SFTP sessions."),Action(L("锁定","Lock"),()=>vault.LockAsync()));
            Row(panel,L("安全设置","Security"),L("密码、恢复密钥及自动锁定","Password, recovery key and automatic locking"),Action(L("管理…","Manage…"),()=>{SelectSection(1);return Task.CompletedTask;}));
            Row(panel,L("同步目标","Sync destination"),sync?.Profile==null?L("尚未配置","Not configured"):"WebDAV · "+sync.Profile.Namespace,Action(L("查看同步","View sync"),()=>{SelectSection(2);return Task.CompletedTask;}));Row(panel,L("备份与恢复","Backup & restore"),L("在恢复或更换设备前保留加密离线副本。","Keep an encrypted offline copy before restoring or changing devices."),Action(L("管理…","Manage…"),()=>{SelectSection(3);return Task.CompletedTask;}));
        }
        else if(section==1)
        {
            Row(panel,L("保险库密码","Vault password"),L("与 WebDAV 服务密码分别管理。","Managed separately from the WebDAV service password."),Action(L("修改密码…","Change password…"),()=>StartFlow("password"),catalog?.ReadOnly==false));Row(panel,L("恢复密钥","Recovery key"),L("生成新密钥后，原恢复密钥失效；保险库密码不变。","Generating a new key invalidates the previous recovery key. The vault password is unchanged."),Action(L("重新生成…","Generate new key…"),()=>StartFlow("renew"),catalog?.ReadOnly==false));Row(panel,L("自动锁定","Automatic locking"),global::Ion.Platform.UILanguage.F($"保险库闲置 {vault.AutoLockInterval.TotalMinutes:0.#} 分钟后锁定，已有会话继续运行。",$"Locks after {vault.AutoLockInterval.TotalMinutes:0.#} idle minutes. Existing sessions continue."));Row(panel,L("本机系统认证","Local system authentication"),L("Windows Hello 尚未提供，继续使用保险库密码或恢复密钥。","Windows Hello is not available. Use the vault password or recovery key."));
        }
        else
        {
            panel.Children.Add(Text(L("加密备份是独立的离线副本，不替代同步。请选择本机盘上的文件。","Encrypted backups are separate offline copies, not a replacement for sync. Choose a file on a local drive."),true));Row(panel,L("导出加密备份","Export encrypted backup"),L("选择保存位置后导出当前库。","Choose a destination for the current encrypted vault."),Action(L("导出…","Export…"),()=>ExportBackup()));Row(panel,L("恢复加密备份","Restore encrypted backup"),L("验证文件、审阅影响，再明确确认。","Validate the file, review its impact, then confirm."),Action(L("选择备份…","Choose backup…"),()=>StartFlow("restore"),catalog?.ReadOnly==false));
        }
        host.Content=new ScrollViewer{Content=panel,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(4,2,8,8)};AccessibleUI.Prepare(panel);
    }
}
