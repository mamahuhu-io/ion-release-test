using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHVaultWindow
{
    readonly TextBox syncEndpoint=new(){Header=L("HTTPS WebDAV 地址","HTTPS WebDAV endpoint"),MaxLength=2048},syncUser=new(){Header=L("用户名","Username"),MaxLength=256},syncDirectory=new(){Header=L("已有专用目录（原文字面路径）","Existing dedicated directory (literal path)"),MaxLength=4096};
    readonly ComboBox syncNamespace=new(){Header=L("同步空间（与其他设备一致）","Namespace (match other devices)"),ItemsSource=new[]{"production","development"},SelectedIndex=0,HorizontalAlignment=HorizontalAlignment.Stretch};
    readonly PasswordBox syncServiceSecret=new(){Header=L("WebDAV 应用密码","WebDAV app password"),MaxLength=4096},syncVaultSecret=new(){Header=L("云库密码","Cloud vault password"),MaxLength=4096},syncHeaderSecret=new(){Header=L("所选一侧的保险库密码","Selected vault password"),MaxLength=4096};
    readonly CheckBox syncUseRecovery=new(){Content=L("改用云库恢复密钥","Use cloud recovery key")},syncHeaderRecovery=new(){Content=L("改用所选一侧的恢复密钥","Use selected recovery key")},syncConfirmed=new(){Content=L("已核对目标和本次操作的影响","I reviewed the target and effects of this operation")};
    readonly Button cancelOperation=new(){Content=L("取消操作","Cancel operation"),Visibility=Visibility.Collapsed};
    SSHVaultSecurityReview? syncDeletedReview;SyncTargetReview? syncTargetReview;SyncJoinReview? syncJoinReview;SyncConflictReview? syncConflictReview;SyncPasswordChoiceReview? syncPasswordReview;
    readonly Dictionary<string,bool> syncChoices=new(StringComparer.Ordinal);
    SyncDeletedItem[] syncDeleted=[];SyncDeletedItem? syncDeletedSelection;
    bool fillingSyncForm,targetHasRemote,syncProgressActive;string? syncError;Button? syncResolveButton;
    bool IsSyncFlow=>flow?.StartsWith("sync-",StringComparison.Ordinal)==true;
    bool SyncDraft=>IsSyncFlow&&flow!="sync-ready"&&(step>0||syncTargetReview!=null||syncJoinReview!=null||syncConflictReview!=null||syncEndpoint.Text.Length>0||syncUser.Text.Length>0||syncDirectory.Text.Length>1||syncNamespace.SelectedIndex>0||syncVaultSecret.Password.Length>0||syncServiceSecret.Password.Length>0||syncDeletedSelection!=null);
    void InitializeSyncUI()
    {
        foreach(var input in new[]{syncEndpoint,syncUser,syncDirectory})input.RegisterPropertyChangedCallback(TextBox.TextProperty,(_,_)=>SyncTargetEdited());syncNamespace.RegisterPropertyChangedCallback(ComboBox.SelectedIndexProperty,(_,_)=>SyncTargetEdited());syncServiceSecret.RegisterPropertyChangedCallback(PasswordBox.PasswordProperty,(_,_)=>{if(syncServiceSecret.Password.Length>0)SyncTargetEdited();});
        syncUseRecovery.Checked+=(_,_)=>JoinCredentialMode();syncUseRecovery.Unchecked+=(_,_)=>JoinCredentialMode();
        syncHeaderRecovery.Checked+=(_,_)=>HeaderCredentialMode();syncHeaderRecovery.Unchecked+=(_,_)=>HeaderCredentialMode();syncHeaderSecret.RegisterPropertyChangedCallback(PasswordBox.PasswordProperty,(_,_)=>{if(!fillingSyncForm&&!busy&&syncHeaderSecret.Password.Length>0){syncPasswordReview=null;UpdateSyncResolve();}});
        cancelOperation.Click+=(_,_)=>{operation?.Cancel();Report(L("正在取消，等待当前请求收尾…","Cancelling; waiting for the request to finish…"));};
    }
    void SyncTargetEdited(){if(fillingSyncForm||busy||flow!="sync-target")return;syncTargetReview?.Dispose();syncTargetReview=null;step=0;syncConfirmed.IsChecked=false;}
    void JoinCredentialMode(){if(flow!="sync-join"||fillingSyncForm||busy)return;syncJoinReview?.Dispose();syncJoinReview=null;step=0;syncConfirmed.IsChecked=false;syncVaultSecret.Password="";syncVaultSecret.Header=syncUseRecovery.IsChecked==true?L("云库恢复密钥","Cloud recovery key"):L("云库密码","Cloud vault password");}
    void HeaderCredentialMode(){if(flow!="sync-conflicts"||fillingSyncForm||busy)return;syncPasswordReview=null;syncHeaderSecret.Password="";syncHeaderSecret.Header=syncHeaderRecovery.IsChecked==true?L("所选一侧的恢复密钥","Selected recovery key"):L("所选一侧的保险库密码","Selected vault password");UpdateSyncResolve();}
    void ClearSyncFlow()
    {
        syncTargetReview?.Dispose();syncTargetReview=null;syncJoinReview?.Dispose();syncJoinReview=null;syncConflictReview=null;syncPasswordReview=null;syncChoices.Clear();syncResolveButton=null;syncDeletedSelection=null;syncDeletedReview=null;
        fillingSyncForm=true;try{syncEndpoint.Text=syncUser.Text=syncDirectory.Text="";syncNamespace.SelectedIndex=0;syncServiceSecret.Password=syncVaultSecret.Password=syncHeaderSecret.Password="";syncUseRecovery.IsChecked=syncHeaderRecovery.IsChecked=syncConfirmed.IsChecked=false;}finally{fillingSyncForm=false;}
    }
    async Task StartSyncFlow(string kind)
    {
        if(busy||presenting||!await ConfirmDiscard())return;ClearFlow();flow="sync-"+kind;step=0;syncError=null;SelectSection(2);Report("");
        if(kind=="target")
        {
            fillingSyncForm=true;try{syncEndpoint.Text=sync?.Profile?.Endpoint??"";syncUser.Text=sync?.Profile?.Username??"";syncDirectory.Text=sync?.Profile?.Directory??"/";syncNamespace.SelectedItem=sync?.Profile?.Namespace??"production";}finally{fillingSyncForm=false;}
        }
        Render();
    }
    static string SyncDate(string? value)
    {
        if(value==null)return L("尚未同步","Never synced");try{return DateTimeOffset.Parse("2001-01-01T00:00:00Z").AddSeconds(double.Parse(value,System.Globalization.CultureInfo.InvariantCulture)).ToLocalTime().ToString("yyyy-MM-dd HH:mm:ss");}catch{return L("无法读取上次同步时间","Last sync time unavailable");}
    }
    void BuildSyncOverview(StackPanel panel)
    {
        if(vault.Exists&&!vault.IsUnlocked){panel.Children.Add(Text(L("解锁本机保险库后配置或同步。已有终端会话继续运行。","Unlock the local vault to configure or sync. Existing terminal sessions continue."),true));panel.Children.Add(Action(L("解锁保险库…","Unlock vault…"),()=>StartFlow("unlock"),primary:true));return;}
        panel.Children.Add(Text(L("上传前加密。同步主机与分组；密码和私钥口令需在主机中明确允许。私钥文件、本机路径和终端历史不上传。","Encrypted before upload. Hosts and groups sync; passwords/passphrases require per-host consent. Private key files, local paths and terminal history stay local."),true));
        if(sync?.ForeignLink==true){panel.Children.Add(Text(L("当前库关联不受支持的后端，只读保留。请在原平台备份并解除关联后再配置 WebDAV。","This vault links to an unsupported backend and remains read-only. Back up and unlink on the original platform before configuring WebDAV.")));return;}
        if(sync?.Profile is{} profile)Row(panel,L("WebDAV 目标","WebDAV destination"),SFTPEntry.DisplayText(profile.Target().Vault.AbsoluteUri)+"\n"+SFTPEntry.DisplayText(profile.Username)+" · "+profile.Namespace,Action(L("更改…","Change…"),()=>StartSyncFlow("target")));
        else{panel.Children.Add(Text(L("配置同一 WebDAV 目标与空间，即可在 Windows 和 macOS 间同步。","Configure the same WebDAV destination and namespace to sync between Windows and macOS.")));panel.Children.Add(Action(L("配置 WebDAV…","Configure WebDAV…"),()=>StartSyncFlow("target"),primary:true));return;}
        bool enabled=sync.Enabled;Row(panel,L("同步状态","Sync status"),enabled?L("同步已启用","Sync enabled"):L("同步已关闭；本机与云端副本均保留。","Sync disabled; local and cloud copies are retained."));panel.Children.Add(Text(L("上次同步：","Last synced: ")+SyncDate(sync.LastSuccess),true));if(sync.Pending)panel.Children.Add(Text(L("有待确认上传。远端可能已接收，下次同步会先核对，不会盲目重建。","An upload awaits confirmation. The remote may have received it; the next sync reconciles before writing.")));
        if(syncError!=null||sync.Failure!=null)panel.Children.Add(Text((sync.Failure??syncError!)+"\n"+SyncAdvice(sync.FailureCode)));
        bool cooling=sync.RetryAt is{} until&&until>DateTimeOffset.UtcNow;if(cooling)panel.Children.Add(Text(L("服务器要求等待至：","Server requested a pause until: ")+sync.RetryAt!.Value.ToLocalTime().ToString("HH:mm:ss")));
        if(vault.IsUnlocked)panel.Children.Add(enabled?Buttons(Action(L("立即同步／重试","Sync now / retry"),()=>SyncNow(),!cooling,primary:true),Action(L("关闭同步…","Turn off sync…"),()=>StartSyncFlow("disable"))):Buttons(Action(L("启用并同步…","Enable and sync…"),()=>StartSyncFlow("create"),!cooling,primary:true),Action(L("加入已有云库…","Join cloud vault…"),()=>StartSyncFlow("join"),!cooling)));
        else panel.Children.Add(Action(L("加入已有云库…","Join cloud vault…"),()=>StartSyncFlow("join"),!cooling,primary:true));
        if(!vault.Exists)panel.Children.Add(Action(L("先创建本机保险库…","Create a local vault first…"),()=>StartFlow("create")));
        var options=new StackPanel{Spacing=10};options.Children.Add(Text(L("关闭同步保留两端数据；解除本机关联不删除云端库。切换账号或目标需重新探测和审阅。","Turning sync off retains both copies; forgetting this device's link never deletes the cloud vault. A changed account or destination requires a fresh probe and review."),true));options.Children.Add(Action(L("解除本机关联…","Forget local sync link…"),()=>StartSyncFlow("forget"),vault.IsUnlocked&&!enabled));panel.Children.Add(new Expander{Header=L("同步选项","Sync options"),Content=options,HorizontalAlignment=HorizontalAlignment.Stretch});
        if(syncDeleted.Length>0){var rows=new StackPanel{Spacing=6};foreach(var item in syncDeleted){var entry=item;Row(rows,SFTPEntry.DisplayText(item.Title),item.Kind=="group"?L("分组","Group"):L("主机","Host"),Action(L("恢复…","Restore…"),async()=>{await StartSyncFlow("deleted");if(flow=="sync-deleted"){syncDeletedReview=await vault.ReviewSecurityAsync();if(flow=="sync-deleted"&&!closed){syncDeletedSelection=entry;Render();}}}));}var deletedScroll=new ScrollViewer{Content=rows,MaxHeight=180,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};panel.Children.Add(new Expander{Header=global::Ion.Platform.UILanguage.F($"最近删除 · {syncDeleted.Length}",$"Recently deleted · {syncDeleted.Length}"),Content=new StackPanel{Spacing=8,Children={deletedScroll,Text(L("先恢复父分组，再恢复子项。此操作恢复至本机，下次同步才传播。历史删除标记不等于永久擦除。","Restore parent groups before children. Restores locally; sync next to propagate. A tombstone is not permanent erasure."),true)}},HorizontalAlignment=HorizontalAlignment.Stretch});}
        panel.Children.Add(Action(L("刷新状态","Refresh status"),Refresh));
    }
    static string SyncAdvice(string? code)=>code switch
    {
        "authentication"=>L("检查 WebDAV 账号和应用密码后重新配置目标。","Check the WebDAV account/app password, then configure the target again."),
        "tls"=>L("检查最终 HTTPS 地址及证书。","Check the final HTTPS endpoint and certificate."),
        "missing" or "different_vault"=>L("重新检查目标或加入已有云库，不会直接覆盖。","Review the destination or join the existing cloud vault; it will not be overwritten."),
        "target_changed"=>L("重新探测并确认目标。","Probe and confirm the destination again."),
        "local_changed" or "remote_changed"=>L("状态已变化，请重新同步并审阅。","State changed. Sync and review again."),
        "rate_limited" or "service_unavailable"=>L("遵循服务器等待时间后刷新状态重试。","Wait as requested by the server, then refresh and retry."),
        _=>L("本机修改保留，可检查连接后重试；取消不会撤回已提交的远端写入。","Local edits are retained. Check the connection and retry; cancelling does not undo committed remote writes.")
    };
    FrameworkElement BuildSyncFlow()
    {
        var panel=new StackPanel{Spacing=12};activeFlowPanel=panel;string title=flow switch{"sync-target"=>L("配置 WebDAV","Configure WebDAV"),"sync-join"=>L("加入已有云库","Join cloud vault"),"sync-ready"=>L("目标已就绪","Destination ready"),"sync-conflicts"=>L("审阅并发修改","Review concurrent changes"),"sync-deleted"=>L("恢复已删除记录","Restore deleted record"),"sync-disable"=>L("关闭同步","Turn off sync"),"sync-forget"=>L("解除本机关联","Forget local sync link"),_=>L("启用并同步","Enable and sync")};panel.Children.Add(new TextBlock{Text=title,FontSize=23,TextWrapping=TextWrapping.Wrap});
        if(flow=="sync-conflicts")BuildSyncConflicts(panel);
        else if(flow=="sync-ready")
        {
            panel.Children.Add(Text(targetHasRemote?L("该目标已有云库。请用它的保险库密码或恢复密钥预览加入；WebDAV 应用密码与保险库密码不同。","A cloud vault exists. Preview joining with its vault password or recovery key; this is different from the WebDAV app password."):L("该目标尚无云库。创建本机保险库后，可启用同步来创建云端副本。","No cloud vault exists at this destination. With a local vault, enable sync to create the cloud copy.")));panel.Children.Add(Action(targetHasRemote?L("预览加入…","Preview joining…"):L("启用并同步…","Enable and sync…"),()=>StartSyncFlow(targetHasRemote?"join":"create"),targetHasRemote||vault.IsUnlocked,primary:true));if(!vault.Exists&&!targetHasRemote)panel.Children.Add(Action(L("创建本机保险库…","Create local vault…"),()=>StartFlow("create")));panel.Children.Add(Action(L("查看同步状态","View sync status"),()=>{ClearFlow();Render();return Task.CompletedTask;}));
        }
        else if(flow=="sync-target")BuildSyncTarget(panel);
        else if(flow=="sync-join")BuildSyncJoin(panel);
        else
        {
            panel.Children.Add(Text(sync?.Profile==null?L("尚未配置目标。","No destination configured."):SFTPEntry.DisplayText(sync.Profile.Target().Vault.AbsoluteUri),true));panel.Children.Add(Text(flow switch{"sync-disable"=>L("停止后续同步，保留本机及云端所有数据。已有上传若已提交，不会因关闭同步被撤回。","Stops future sync, retaining all local and cloud data. Committed uploads are not undone."),"sync-forget"=>L("仅解除此设备的同步关联，保留本机主机与云端库。下一次关联需重新审阅。同步必须已关闭。","Forgets only this device's sync link. Local hosts and the cloud vault remain. Review again when linking next; sync must be off."),"sync-deleted"=>L("恢复至本机；下次同步传播。请先恢复父分组。","Restore locally; sync next to propagate. Restore parent groups first.")+"\n"+SFTPEntry.DisplayText(syncDeletedSelection?.Title??""),_=>L("将同步此本机保险库。目标无库时创建加密副本，目标已有其他库时停止并要求加入，不会覆盖。密码／私钥口令仅按每台主机的允许设置上传。","Sync this local vault. Creates an encrypted cloud copy if absent; stops for joining if a different vault exists. Passwords/passphrases upload only with per-host consent.")}));Put(panel,syncConfirmed);panel.Children.Add(Action(L("确认执行","Confirm"),ConfirmSyncOperation,primary:true));
        }
        if(flow!="sync-ready")panel.Children.Add(Action(L("取消此流程","Cancel this operation"),CancelFlow));
        foreach(var control in new Control[]{syncEndpoint,syncUser,syncDirectory,syncNamespace,syncServiceSecret,syncVaultSecret,syncHeaderSecret,syncUseRecovery,syncHeaderRecovery,syncConfirmed})control.IsEnabled=!busy&&!presenting;
        AccessibleUI.Prepare(panel);return new ScrollViewer{Content=panel,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled,Padding=new Thickness(4,2,8,8)};
    }
    void BuildSyncTarget(StackPanel panel)
    {
        panel.Children.Add(Text(step==0?L("输入最终 HTTPS 地址和已有专用目录。探测不上传保险库；确认后才将服务凭据保存到本机。","Enter the final HTTPS endpoint and an existing dedicated directory. Probing never uploads a vault; credentials are saved locally only after confirmation."):L("探测 → 审阅目标 → 就绪","Probe → Review destination → Ready"),true));
        if(step==0){Put(panel,syncEndpoint,syncUser,syncDirectory,syncNamespace,syncServiceSecret);panel.Children.Add(Action(L("测试并继续","Test and continue"),ReviewSyncTarget,primary:true));}
        else if(syncTargetReview!=null){panel.Children.Add(Text(SFTPEntry.DisplayText(SyncCandidate().Target().Vault.AbsoluteUri)));panel.Children.Add(Text(SFTPEntry.DisplayText(syncUser.Text)+" · "+(string)syncNamespace.SelectedItem,true));panel.Children.Add(Text(syncTargetReview.RemoteExists?L("已有云库；确认目标后进入加入预览。","Cloud vault exists; preview joining after confirming the destination."):L("尚无云库；确认目标不会上传，启用同步后才创建。","No cloud vault; confirming the destination does not upload. Enable sync to create it.")));if(syncTargetReview.Relinks)panel.Children.Add(Text(L("将切换关联，保留原保险库及待确认上传的加密回滚副本；原云库不删除。","Switches the link, retaining an encrypted rollback copy including pending uploads; the previous cloud vault is retained.")));Put(panel,syncConfirmed);panel.Children.Add(Buttons(Action(L("返回修改","Back"),()=>{syncTargetReview?.Dispose();syncTargetReview=null;step=0;syncConfirmed.IsChecked=false;Render();return Task.CompletedTask;}),Action(L("确认使用此目标","Confirm destination"),ApplySyncTarget,primary:true)));}
    }
    void BuildSyncJoin(StackPanel panel)
    {
        panel.Children.Add(Text(step==0?L("解锁 → 审阅合并 → 就绪","Unlock → Review merge → Ready"):L("解锁完成 → 审阅合并 → 就绪","Unlocked → Review merge → Ready"),true));
        if(step==0){panel.Children.Add(Text(L("输入其他设备上的云库密码或恢复密钥，不是 Windows 登录密码或 WebDAV 应用密码。预览不上传，也不修改本机库。","Use the cloud vault password or recovery key from another device, not a Windows login or WebDAV app password. Preview never uploads or changes the local vault."),true));Put(panel,syncUseRecovery,syncVaultSecret);panel.Children.Add(Action(L("预览并继续","Preview and continue"),ReviewSyncJoin,primary:true));}
        else if(syncJoinReview!=null){panel.Children.Add(Text(global::Ion.Platform.UILanguage.F($"合并后：{syncJoinReview.Hosts} 台主机 · {syncJoinReview.Groups} 个分组；{syncJoinReview.MissingKeys} 个私钥需要本机绑定。",$"After merge: {syncJoinReview.Hosts} hosts · {syncJoinReview.Groups} groups; {syncJoinReview.MissingKeys} private keys need local binding.")));panel.Children.Add(Text(L("确认后合并预览记录并启用同步，保留原本机库加密备份。此设备将使用云库的密码及恢复密钥；私钥文件仍需本机绑定。本步不上传，随后可立即同步合并记录。","Confirming merges the preview and enables sync, retaining an encrypted backup of the original local vault. This device will use the cloud vault's password and recovery key. Private keys still require local binding. This step does not upload; sync the merged records next."),true));Put(panel,syncConfirmed);panel.Children.Add(Buttons(Action(L("返回","Back"),()=>{syncJoinReview?.Dispose();syncJoinReview=null;step=0;syncConfirmed.IsChecked=false;Render();return Task.CompletedTask;}),Action(L("确认合并并加入","Confirm merge and join"),ApplySyncJoin,primary:true)));}
    }
    void BuildSyncConflicts(StackPanel panel)
    {
        panel.Children.Add(Text(L("逐项选择保留哪一侧；凭据不在摘要中显示。审阅期间库或目标变化会要求重新审阅。","Choose a side for each record. Credentials are hidden in summaries. A changed vault or destination requires a new review."),true));
        foreach(var item in syncConflictReview?.Details??[])
        {
            bool password=item.Id=="$password";var card=new StackPanel{Spacing=6};card.Children.Add(Text(password?L("密码与恢复设置冲突","Password and recovery settings conflict"):SFTPEntry.DisplayText(item.Title)));card.Children.Add(Text(L("本机：","Local: ")+SFTPEntry.DisplayText(item.Local)+"\n"+L("云端：","Cloud: ")+SFTPEntry.DisplayText(item.Remote),true));var choice=new ComboBox{Header=L("保留哪一侧","Keep"),ItemsSource=new[]{L("本机","This device"),L("云端","Cloud")},SelectedIndex=syncChoices.TryGetValue(item.Id,out bool local)?(local?0:1):-1,PlaceholderText=L("请选择…","Choose…"),HorizontalAlignment=HorizontalAlignment.Stretch};choice.IsEnabled=!busy;choice.SelectionChanged+=(_,_)=>{if(choice.SelectedIndex<0)return;bool selected=choice.SelectedIndex==0;if(syncChoices.TryGetValue(item.Id,out bool previous)&&previous==selected)return;syncChoices[item.Id]=selected;if(password){syncPasswordReview=null;syncHeaderSecret.Password="";}UpdateSyncResolve();};card.Children.Add(choice);
            panel.Children.Add(new Border{Padding=new Thickness(10),CornerRadius=new CornerRadius(6),BorderThickness=new Thickness(1),BorderBrush=(Microsoft.UI.Xaml.Media.Brush)Application.Current.Resources["ControlStrokeColorDefaultBrush"],Child=card});
        }
        if(syncConflictReview?.Items.Contains("$password")==true){panel.Children.Add(Text(L("验证所选一侧的保险库密码或恢复密钥后才能应用；不使用 WebDAV 服务密码。","Validate the selected side's vault password or recovery key before applying; do not use the WebDAV service password."),true));Put(panel,syncHeaderRecovery,syncHeaderSecret);panel.Children.Add(Action(syncPasswordReview==null?L("验证所选设置","Validate selected settings"):L("已验证，可重新验证","Validated; verify again"),ValidateSyncHeader));}
        syncResolveButton=Action(L("应用选择并同步","Apply choices and sync"),ResolveSync,primary:true);UpdateSyncResolve();panel.Children.Add(syncResolveButton);panel.Children.Add(Action(L("重新获取并审阅","Fetch and review again"),()=>SyncNow()));
    }
    void UpdateSyncResolve(){if(syncResolveButton!=null)syncResolveButton.IsEnabled=!busy&&syncConflictReview!=null&&syncConflictReview.Items.All(syncChoices.ContainsKey)&&(!syncConflictReview.Items.Contains("$password")||syncPasswordReview!=null);}
}
