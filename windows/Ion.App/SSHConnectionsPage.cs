using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using static Ion.Platform.UILanguage;
namespace Ion.App;

public sealed record SSHConnectionRow(SSHCatalogEntry Entry)
{
    public string Title=>(Entry.Favorite?"★ ":"")+SFTPEntry.DisplayText(Entry.Title);
    public string Detail=>SFTPEntry.DisplayText(Entry.Alias)+" · "+SFTPEntry.DisplayText(Entry.Endpoint)+" · "+(Entry.Managed?L("保险库","Vault"):L("外部配置 · 只读","External config · Read-only"))+(Entry.Group.Length>0?" · "+SFTPEntry.DisplayText(Entry.Group):"")+(Entry.Unavailable!=null?L(" · 需原生 SSH"," · Native SSH required"):"");
}
sealed record SSHBrowserResult(SSHCatalogEntry? Target,SSHCatalogSnapshot? Catalog,bool VaultTools=false);
sealed partial class SSHConnectionsPage
{
    readonly SSHVaultService vault;
    ContentDialog page;
    readonly Grid body=new(){RowSpacing=12};
    nint owner;
    readonly string? externalHome,systemConfig;
    readonly TextBlock state=new(){TextWrapping=TextWrapping.Wrap},notice=new(){TextWrapping=TextWrapping.Wrap,Visibility=Visibility.Collapsed},empty=new(){TextWrapping=TextWrapping.Wrap,Margin=new Thickness(12)};
    readonly PasswordBox unlock=new(){Header=L("保险库密码","Vault password"),MaxLength=4096};
    readonly Button unlockButton=new(){Content=L("解锁保险库","Unlock vault")},connectButton=new(){Content=L("连接","Connect")},editButton=new(){Content=L("编辑…","Edit…")},moveButton=new(){Content=L("移动到分组…","Move to group…")},starButton=new(){Content=L("收藏 / 取消收藏","Favorite / Unfavorite")},newButton=new(){Content=L("新主机…","New host…")},groupsButton=new(){Content=L("管理分组…","Manage groups…")};
    readonly TextBox query=new(){PlaceholderText=L("搜索名称、别名、地址、标签…","Search name, alias, address, tags…"),MinWidth=180,MaxLength=1024};
    readonly ComboBox category=new(){ItemsSource=new[]{L("全部连接","All connections"),L("收藏","Favorites"),L("最近","Recent")},SelectedIndex=0};
    readonly ComboBox source=new(){ItemsSource=new[]{L("全部来源","All sources"),L("保险库","Vault"),L("外部 SSH config","External SSH config")},SelectedIndex=0};
    readonly ComboBox groups=new(){MinWidth=160,MaxWidth=400};
    readonly ListView list=new(){SelectionMode=ListViewSelectionMode.Extended,HorizontalContentAlignment=HorizontalAlignment.Stretch};
    readonly TextBox details=new(){Header=L("连接详情","Connection details"),IsReadOnly=true,AcceptsReturn=true,TextWrapping=TextWrapping.Wrap,MinHeight=90,MaxHeight=160};
    readonly CancellationTokenSource lifetime=new();
    CancellationTokenSource? operation;
    ContentDialog? activeDialog;
    internal Action<ContentDialog>? DialogObserver;
    Action? eraseDraft;
    SSHCatalogSnapshot? snapshot;
    SSHCatalogEntry[] external=[];
    SSHBrowserResult? result;
    bool busy,refreshing,closed;
    long revision;
    public bool Busy=>busy||activeDialog!=null;
    public Action? ClosePage {get;set;}
    public void Cancel(){if(activeDialog!=null){activeDialog.Hide();Report(L("请完成当前操作或明确放弃修改。","Finish the current operation or explicitly discard edits."));}else operation?.Cancel();}
    sealed record GroupOption(Guid? Id,string Label,bool Ungrouped=false){public override string ToString()=>Label;}
    SSHCatalogEntry[] Selected=>list.SelectedItems.OfType<SSHConnectionRow>().Select(r=>r.Entry).ToArray();
    public SSHConnectionsPage(XamlRoot root,ElementTheme theme,SSHVaultService vault,nint owner,string? externalHome=null,string? systemConfig=null)
    {
        this.vault=vault;this.owner=owner;this.externalHome=externalHome;this.systemConfig=systemConfig;
        page=new(){XamlRoot=root,RequestedTheme=theme,Title=L("SSH 连接","SSH connections"),CloseButtonText=L("关闭","Close")};
        var (tools,refresh,copy,actions)=BuildLayout();
        tools.Click+=(_,_)=>RequestVault();unlockButton.Click+=async(_,_)=>await UnlockVault();
        list.ItemsSource=Array.Empty<SSHConnectionRow>();list.ItemTemplate=(DataTemplate)XamlReader.Load("""<DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"><StackPanel Padding="4,8" Spacing="4"><TextBlock Text="{Binding Title}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/><TextBlock Text="{Binding Detail}" FontSize="12" Opacity="0.7" TextTrimming="CharacterEllipsis"/></StackPanel></DataTemplate>""");
        query.TextChanging+=(_,_)=>Filter();category.SelectionChanged+=(_,_)=>Filter();source.SelectionChanged+=(_,_)=>Filter();groups.SelectionChanged+=(_,_)=>Filter();list.SelectionChanged+=(_,_)=>Selection();
        refresh.Click+=async(_,_)=>{if(!Busy)await Refresh();};connectButton.Click+=(_,_)=>Connect();list.DoubleTapped+=(_,_)=>Connect();list.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Enter){e.Handled=true;Connect();}};
        copy.Click+=(_,_)=>{if(Selected is not [var row])return;try{var data=new DataPackage();data.SetText(row.Managed?"ssh --ion-vault "+row.Alias:"ssh.exe "+row.Alias);Clipboard.SetContent(data);Clipboard.Flush();Report(row.Managed?L("已复制保险库连接命令。","Copied vault connection command."):L("已复制原生命令；原生 SSH 不绑定文件面板。","Copied native command; native SSH does not attach the file panel."));}catch(Exception ex){Report(ex.Message);}};
        newButton.Click+=async(_,_)=>await EditHost(null);editButton.Click+=async(_,_)=>{if(Selected is [var row]&&row.Managed)await EditHost(row);};moveButton.Click+=async(_,_)=>await MoveHosts();groupsButton.Click+=async(_,_)=>await ManageGroups();starButton.Click+=async(_,_)=>{var rows=Selected;var expected=snapshot;if(expected==null||rows.Length==0)return;bool favorite=!rows.All(r=>r.Favorite);await Run(token=>vault.EditCatalogAsync(expected,d=>{foreach(var row in rows)SSHHostEditing.Favorite(d,row,favorite);},token),L("收藏已更新。","Favorites updated."));};
        var more=new Button{Content=L("更多主机操作…","More host actions…")};advancedPanel!.Children.Add(more);AddImportButton(toolbar);more.Click+=(_,_)=>{if(Selected is [var row]&&row.Managed&&snapshot is{ReadOnly:false} expected&&!Busy)HostActions(row,expected).ShowAt(more);else Report(L("请选择一台可编辑的保险库主机。","Select one editable vault host."));};
        list.RightTapped+=(_,e)=>
        {
            DependencyObject? node=e.OriginalSource as DependencyObject;while(node!=null&&node is not ListViewItem&&!ReferenceEquals(node,list))node=VisualTreeHelper.GetParent(node);if(node is not ListViewItem{Content:SSHConnectionRow clicked})return;if(!Selected.Any(r=>r.Id==clicked.Entry.Id)){list.SelectedItems.Clear();list.SelectedItems.Add(clicked);}
            if(Selected is not [var row]||!row.Managed||snapshot is not{ReadOnly:false} expected||Busy)return;
            HostActions(row,expected).ShowAt(list,new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions{Position=e.GetPosition(list)});e.Handled=true;
        };
        body.KeyDown+=(_,_)=>vault.Touch();body.PointerPressed+=(_,_)=>vault.Touch();vault.LockRequested+=Locked;
        AccessibleUI.Prepare(body);AccessibleUI.Status(notice,L("连接操作结果","Connection action result"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(query,L("搜索 SSH 连接","Search SSH connections"));Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(list,L("按来源区分的 SSH 连接","SSH connections by source"));
    }
    static string GroupLabel(IEnumerable<SSHGroupChoice> groups,SSHGroupChoice group)=>SFTPEntry.DisplayText(group.PathName)+(groups.Count(g=>g.PathName.Equals(group.PathName,StringComparison.OrdinalIgnoreCase))>1?" · "+group.Id.ToString()[..8]:"");
    void Report(string message){if(closed)return;notice.Text=message;notice.Visibility=string.IsNullOrWhiteSpace(message)?Visibility.Collapsed:Visibility.Visible;}
    void Locked()=>body.DispatcherQueue.TryEnqueue(()=>{if(closed)return;revision++;snapshot=null;refreshing=true;groups.ItemsSource=new[]{new GroupOption(null,L("全部分组","All groups")),new GroupOption(null,L("未分组","Ungrouped"),true)};groups.SelectedIndex=0;refreshing=false;eraseDraft?.Invoke();activeDialog?.Hide();unlock.Password="";Filter();State();Report(L("保险库已锁定；保险库详情与编辑输入已清除。外部配置仍可浏览。","Vault locked; vault details and editor input cleared. External config remains available."));});
    void State(){state.Text=vault.Exists?L("保险库已锁定","Vault locked"):L("尚无保险库","No vault");vaultHint.Visibility=vault.IsUnlocked?Visibility.Collapsed:Visibility.Visible;unlockButton.Visibility=vault.Exists&&!vault.IsUnlocked?Visibility.Visible:Visibility.Collapsed;}
    async Task Refresh()
    {
        long current=++revision;try
        {
            var found=await Task.Run(()=>SSHCatalog.ReadExternal(externalHome,systemConfig),lifetime.Token);
            SSHCatalogSnapshot? catalog=null;if(vault.IsUnlocked)try{catalog=await vault.CatalogAsync(lifetime.Token);}catch(Exception ex)when(ex is InvalidOperationException or OperationCanceledException){}
            if(closed||current!=revision)return;external=found.Entries;snapshot=vault.IsUnlocked?catalog:null;
            refreshing=true;var prior=groups.SelectedItem as GroupOption;var options=new[]{new GroupOption(null,L("全部分组","All groups")),new GroupOption(null,L("未分组","Ungrouped"),true)}.Concat((snapshot?.Groups??[]).Select(g=>new GroupOption(g.Id,GroupLabel(snapshot!.Groups,g)))).ToArray();groups.ItemsSource=options;groups.SelectedItem=options.FirstOrDefault(o=>o.Id==prior?.Id&&o.Ungrouped==(prior?.Ungrouped??false))??options[0];refreshing=false;State();Filter(true);if(found.Notice!=null)Report(L("外部配置提示：","External config: ")+found.Notice);
        }
        catch(Exception ex){refreshing=false;Report(ex is OperationCanceledException?L("读取已取消。","Read cancelled."):ex.Message);}
    }
    void Filter(bool preserveSelection=false)
    {
        if(refreshing||closed)return;
        var selectedIds=preserveSelection?Selected.Select(r=>r.Id).ToHashSet():[];
        var externalRows=SSHCatalog.OrganizeExternal(snapshot,external);
        var rows=SSHCatalog.Filter((snapshot?.Entries??[]).Concat(externalRows),query.Text,new[]{"all","favorites","recent"}[Math.Clamp(category.SelectedIndex,0,2)],new[]{"all","vault","openssh"}[Math.Clamp(source.SelectedIndex,0,2)],(groups.SelectedItem as GroupOption)?.Id,snapshot?.Groups);if((groups.SelectedItem as GroupOption)?.Ungrouped==true)rows=rows.Where(r=>r.GroupId==null).ToArray();
        list.ItemsSource=rows.Select(r=>new SSHConnectionRow(r)).ToArray();foreach(var r in list.Items.OfType<SSHConnectionRow>().Where(r=>selectedIds.Contains(r.Entry.Id)))list.SelectedItems.Add(r);count.Text=$"{rows.Length} / {(snapshot?.Entries.Length??0)+external.Length}";empty.Text=rows.Length==0?L("没有匹配的连接。可清空筛选、刷新外部配置，或解锁保险库。","No matching connections. Clear filters, refresh external config, or unlock the vault."):"";empty.Visibility=rows.Length==0?Visibility.Visible:Visibility.Collapsed;Selection();
    }
    void Selection()
    {
        var rows=Selected;bool writable=snapshot is{ReadOnly:false}&&vault.IsUnlocked;
        connectButton.IsEnabled=rows is [var one]&&one.Unavailable==null&&!one.RequiresKeyBinding;editButton.IsEnabled=writable&&rows is [var edit]&&edit.Managed;bool canOrganize=writable&&rows.Length>0&&rows.All(r=>r.Managed||!snapshot!.Entries.Any(v=>v.Alias==r.Alias));moveButton.IsEnabled=starButton.IsEnabled=canOrganize;organizeButton.IsEnabled=canOrganize&&rows.Length==1;newButton.IsEnabled=groupsButton.IsEnabled=importButton.IsEnabled=writable;
        if(Busy){connectButton.IsEnabled=editButton.IsEnabled=organizeButton.IsEnabled=moveButton.IsEnabled=starButton.IsEnabled=newButton.IsEnabled=groupsButton.IsEnabled=importButton.IsEnabled=false;}
        details.Text=rows is [var row]?SFTPEntry.DisplayText(row.Title)+"\n"+SFTPEntry.DisplayText(row.Alias)+" · "+SFTPEntry.DisplayText(row.Endpoint)+"\n"+(row.Managed?L("来源：保险库","Source: vault"):L("来源：外部配置（只读） ","Source: external config (read-only) ")+SFTPEntry.DisplayText(row.SourcePath))+"\n"+L("分组：","Group: ")+SFTPEntry.DisplayText(row.Group)+"\n"+L("标签：","Tags: ")+SFTPEntry.DisplayText(string.Join(", ",row.Tags))+"\n"+(row.RequiresKeyBinding?L("请先编辑并绑定本机私钥。","Edit and bind a local private key first."):row.Unavailable==null?L("可连接；连接后可使用共享 SFTP。","Connect with shared SFTP."):L("此配置需要原生 SSH，请复制命令。","This config needs native SSH. Copy its command.")+"\n"+row.Unavailable):rows.Length>1?global::Ion.Platform.UILanguage.F($"已选 {rows.Length} 项；可移动或收藏；外部配置的附加信息仅保存在本机。",$"{rows.Length} selected; move/favorite are local organization for external hosts."):L("选择连接查看来源与详情；双击或按 Enter 连接。筛选变化会清空选择。","Select a connection for source and details; double-click or Enter to connect. Filter changes clear selection.");
        DrawDetails();
    }
    void LegacyConnect(){if(Busy||Selected is not [var row]||row.Unavailable!=null||row.RequiresKeyBinding)return;result=new(row,row.Managed?snapshot:null);ClosePage?.Invoke();}
    async Task Run(Func<CancellationToken,Task> action,string success)
    {
        if(busy)return;busy=true;operation=CancellationTokenSource.CreateLinkedTokenSource(lifetime.Token);try{await action(operation.Token);await Refresh();Report(success);}catch(Exception ex){Report(ex is OperationCanceledException?L("操作已取消。","Operation cancelled."):ex.Message);}finally{busy=false;operation.Dispose();operation=null;Selection();}
    }
    public async Task<SSHBrowserResult?> ShowAsync(Func<ContentDialog,Task> present)
    {
        page.Content=body;await Refresh();try{await present(page);return result;}finally{closed=true;revision++;vault.LockRequested-=Locked;activityTimer.Stop();lifetime.Cancel();eraseDraft?.Invoke();activeDialog?.Hide();snapshot=null;external=[];unlock.Password="";list.ItemsSource=null;details.Text="";lifetime.Dispose();}
    }
}
