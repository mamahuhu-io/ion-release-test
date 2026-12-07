using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Controls.Primitives;
using static Ion.Platform.UILanguage;
namespace Ion.App;

sealed partial class SSHConnectionsPage
{
    readonly FlowPanel toolbar=new(){Spacing=8},detailActions=new(){Spacing=8};
    readonly StackPanel detailContent=new(){Spacing=12},sidebar=new(){Spacing=10},advancedFields=new(){Spacing=10};
    readonly TextBlock detailTitle=new(){FontSize=24,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold,TextWrapping=TextWrapping.Wrap},detailSubtitle=new(){TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true,Opacity=.7},count=new(){Opacity=.65,FontSize=12};
    readonly Button organizeButton=new(){Content=L("整理…","Organize…")},sourceButton=new(){Content=L("打开配置文件夹","Open config folder")};
    readonly Grid categories=new(){ColumnSpacing=2};
    readonly ToggleButton[] categoryButtons=new ToggleButton[3];
    readonly Grid vaultHint=new(){ColumnSpacing=8};
    readonly Button sourceFilter=new(){Content=L("筛选…","Filters…")};
    bool updatingCategories;
    void UpdateCategories(){updatingCategories=true;try{for(int i=0;i<categoryButtons.Length;i++)if(categoryButtons[i]!=null)categoryButtons[i].IsChecked=category.SelectedIndex==i;}finally{updatingCategories=false;}}
    readonly Grid columns=new(){ColumnSpacing=0};
    readonly DispatcherTimer activityTimer=new(){Interval=TimeSpan.FromSeconds(2)};
    internal Func<SSHCatalogEntry,string>? ActivitySummary;
    string activity="";
    double sidebarWidth=280;
    void SetSidebarWidth(double value){sidebarWidth=Math.Clamp(value,240,320);columns.ColumnDefinitions[0].Width=new GridLength(Math.Min(sidebarWidth,Math.Max(230,body.ActualWidth*.4)));}
    (Button Tools,Button Refresh,Button Copy,FlowPanel Actions) BuildLayout()
    {
        body.RowSpacing=0;body.RowDefinitions.Add(new(){Height=GridLength.Auto});body.RowDefinitions.Add(new());body.RowDefinitions.Add(new(){Height=GridLength.Auto});
        var tools=new Button{Content=L("保险库管理…","Vault management…")};var refresh=new Button{Content=L("刷新","Refresh")};var copy=new Button{Content=L("复制 SSH 命令","Copy SSH command")};
        foreach(var c in new UIElement[]{newButton,groupsButton,refresh,tools})toolbar.Children.Add(c);toolbar.Margin=new Thickness(16,10,16,10);body.Children.Add(toolbar);
        columns.ColumnDefinitions.Add(new(){Width=new GridLength(280)});columns.ColumnDefinitions.Add(new());Grid.SetRow(columns,1);body.Children.Add(columns);
        var heading=new Grid();heading.ColumnDefinitions.Add(new());heading.ColumnDefinitions.Add(new(){Width=GridLength.Auto});heading.Children.Add(new TextBlock{Text=L("SSH 主机","SSH hosts"),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});Grid.SetColumn(count,1);heading.Children.Add(count);
        for(int i=0;i<3;i++)
        {
            int index=i;categories.ColumnDefinitions.Add(new());var button=new ToggleButton{Content=new[]{L("全部","All"),L("收藏","Favorites"),L("最近","Recent")}[i],HorizontalAlignment=HorizontalAlignment.Stretch,Padding=new Thickness(4,5,4,5),MinWidth=0};categoryButtons[i]=button;Grid.SetColumn(button,i);categories.Children.Add(button);
            button.Checked+=(_,_)=>{if(!updatingCategories)category.SelectedIndex=index;};button.Unchecked+=(_,_)=>{if(!updatingCategories&&category.SelectedIndex==index)UpdateCategories();};
            button.Click+=(_,_)=>{category.SelectedIndex=index;UpdateCategories();};button.KeyDown+=(_,e)=>{if(e.Key is Windows.System.VirtualKey.Left or Windows.System.VirtualKey.Right){int next=(index+(e.Key==Windows.System.VirtualKey.Right?1:2))%3;category.SelectedIndex=next;categoryButtons[next].Focus(FocusState.Keyboard);UpdateCategories();e.Handled=true;}};
        }
        category.SelectionChanged+=(_,_)=>UpdateCategories();UpdateCategories();
        foreach(var c in new UIElement[]{heading,query,categories,groups})sidebar.Children.Add(c);query.MinWidth=0;groups.HorizontalAlignment=HorizontalAlignment.Stretch;groups.MinWidth=0;
        vaultHint.ColumnDefinitions.Add(new());vaultHint.ColumnDefinitions.Add(new(){Width=GridLength.Auto});vaultHint.Children.Add(state);Grid.SetColumn(unlockButton,1);vaultHint.Children.Add(unlockButton);sidebar.Children.Add(vaultHint);
        var filterOptions=new StackPanel{Spacing=10,MinWidth=190};filterOptions.Children.Add(new TextBlock{Text=L("连接来源","Connection source")});filterOptions.Children.Add(source);Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(source,L("连接来源","Connection source"));var reset=new Button{Content=L("清空全部筛选","Clear all filters")};reset.Click+=(_,_)=>ClearFilters();filterOptions.Children.Add(reset);sourceFilter.Flyout=new Flyout{Content=filterOptions};toolbar.Children.Add(sourceFilter);
        source.SelectionChanged+=(_,_)=>sourceFilter.Content=source.SelectedIndex==0?L("筛选…","Filters…"):L("来源：","Source: ")+source.SelectedItem?.ToString();
        var left=new Grid{Padding=new Thickness(14),RowSpacing=12};left.RowDefinitions.Add(new(){Height=GridLength.Auto});left.RowDefinitions.Add(new());var filterScroll=new ScrollViewer{Content=sidebar,MaxHeight=360,HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};left.Children.Add(filterScroll);columns.SizeChanged+=(_,_)=>filterScroll.MaxHeight=Math.Max(130,columns.ActualHeight*.58);var files=new Grid();files.Children.Add(list);files.Children.Add(empty);Grid.SetRow(files,1);left.Children.Add(files);columns.Children.Add(new Border{Child=left,BorderThickness=new Thickness(0,0,1,0),BorderBrush=new SolidColorBrush(Windows.UI.Color.FromArgb(45,128,128,128))});
        var right=new StackPanel{Spacing=12};right.Children.Add(detailTitle);right.Children.Add(detailSubtitle);foreach(var b in new[]{connectButton,editButton,organizeButton,starButton,moveButton})detailActions.Children.Add(b);right.Children.Add(detailActions);right.Children.Add(detailContent);connectButton.Content=L("在新页签连接","Connect in new tab");
        var advanced=new Expander{Header=L("高级配置与来源","Advanced and configuration source"),HorizontalAlignment=HorizontalAlignment.Stretch};var advancedBody=new StackPanel{Spacing=10};details.Visibility=Visibility.Collapsed;advancedBody.Children.Add(details);advancedBody.Children.Add(advancedFields);advancedBody.Children.Add(copy);advancedBody.Children.Add(sourceButton);advanced.Content=advancedBody;right.Children.Add(advanced);advancedPanel=advancedBody;
        var detailScroll=new ScrollViewer{Content=right,Padding=new Thickness(24),HorizontalScrollBarVisibility=ScrollBarVisibility.Disabled};Grid.SetColumn(detailScroll,1);columns.Children.Add(detailScroll);
        notice.Margin=new Thickness(16,10,16,10);Grid.SetRow(notice,2);body.Children.Add(notice);
        body.KeyDown+=(_,e)=>{bool control=(Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(Windows.System.VirtualKey.Control)&Windows.UI.Core.CoreVirtualKeyStates.Down)!=0;if(control&&e.Key==Windows.System.VirtualKey.F&&activeDialog==null){query.Focus(FocusState.Keyboard);e.Handled=true;}};
        var resize=new Microsoft.UI.Xaml.Controls.Primitives.Thumb{Width=8,HorizontalAlignment=HorizontalAlignment.Right,VerticalAlignment=VerticalAlignment.Stretch,Template=(ControlTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("<ControlTemplate xmlns=\"http://schemas.microsoft.com/winfx/2006/xaml/presentation\"><Border Background=\"Transparent\"/></ControlTemplate>")};Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(resize,L("调整主机列表宽度","Resize host list; use Left and Right arrows"));ToolTipService.SetToolTip(resize,L("拖动调整列表宽度，或使用左右方向键","Drag to resize the list, or use Left and Right arrows"));resize.DragDelta+=(_,e)=>SetSidebarWidth(sidebarWidth+e.HorizontalChange);resize.KeyDown+=(_,e)=>{if(e.Key is Windows.System.VirtualKey.Left or Windows.System.VirtualKey.Right){SetSidebarWidth(sidebarWidth+(e.Key==Windows.System.VirtualKey.Right?10:-10));e.Handled=true;}};columns.Children.Add(resize);
        body.SizeChanged+=(_,_)=>SetSidebarWidth(sidebarWidth);
        organizeButton.Click+=async(_,_)=>{if(Selected is [var row]){if(row.Managed)await EditHost(row);else await OrganizeExternal(row);}};
        sourceButton.Click+=async(_,_)=>{if(Selected is not [var row]||row.Managed)return;try{await Windows.System.Launcher.LaunchFolderPathAsync(Path.GetDirectoryName(row.SourcePath)!);}catch(Exception ex){Report(ex.Message);}};
        activityTimer.Tick+=(_,_)=>{var next=Selected is [var row]?ActivitySummary?.Invoke(row)??"":"";if(next!=activity){activity=next;Selection();}};activityTimer.Start();
        return(tools,refresh,copy,detailActions);
    }
    StackPanel? advancedPanel;
    void ClearFilters(){query.Text="";category.SelectedIndex=source.SelectedIndex=groups.SelectedIndex=0;}
    void DrawDetails()
    {
        detailContent.Children.Clear();advancedFields.Children.Clear();detailSubtitle.Text="";
        if(Selected is [var row])
        {
            detailTitle.Text=SFTPEntry.DisplayText(row.Title);detailSubtitle.Text=SFTPEntry.DisplayText(row.Alias)+" · "+SFTPEntry.DisplayText(row.Endpoint)+" · "+(row.Managed?L("保险库","Vault"):L("外部配置 · 只读","External config · Read-only"));
            void SectionTo(StackPanel target,string title,params(string,string)[] fields){target.Children.Add(new TextBlock{Text=title,FontWeight=Microsoft.UI.Text.FontWeights.SemiBold,Margin=new Thickness(0,16,0,0)});foreach(var (label,value) in fields){var pair=new Grid{ColumnSpacing=12};pair.ColumnDefinitions.Add(new(){Width=new GridLength(105)});pair.ColumnDefinitions.Add(new());pair.Children.Add(new TextBlock{Text=label,Opacity=.65,TextWrapping=TextWrapping.Wrap});var text=new TextBlock{Text=SFTPEntry.DisplayText(value),TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true};Grid.SetColumn(text,1);pair.Children.Add(text);target.Children.Add(pair);}}
            void Section(string title,params(string,string)[] fields)=>SectionTo(detailContent,title,fields);
            Section(L("连接信息","Connection"),(L("主机地址","Hostname"),row.Connection.Hostname),(L("用户／端口","User / port"),row.Connection.User+" · "+row.Connection.Port),(L("认证","Authentication"),row.Authentication switch{"password"=>L("密码／交互认证","Password / interactive"),"privateKey"=>L("本机私钥","Local private key"),"agent"=>"SSH Agent",_=>L("OpenSSH 默认","OpenSSH default")}));
            if(!row.Managed&&snapshot?.Entries.Any(v=>v.Alias==row.Alias)==true)detailContent.Children.Add(new TextBlock{Text=L("此别名也存在于保险库中：外部连接仍可使用。若要保存本机组织信息，请先修改保险库别名，避免云合并时发生别名冲突。","This alias also exists in the vault. External connections remain available. Rename the vault alias before saving external organization to avoid a cloud merge conflict."),TextWrapping=TextWrapping.Wrap,Opacity=.75});
            if(row.RequiresKeyBinding)detailContent.Children.Add(new TextBlock{Text=L("需要绑定本机私钥。点击编辑选择文件；私钥及路径不会上传。","Bind a local private key using Edit. Key files and paths stay on this device."),TextWrapping=TextWrapping.Wrap});
            if(row.Unavailable!=null)detailContent.Children.Add(new TextBlock{Text=L("需要原生 SSH：","Native SSH required: ")+row.Unavailable,TextWrapping=TextWrapping.Wrap});
            var running=ActivitySummary?.Invoke(row);if(!string.IsNullOrEmpty(running))Section(L("活动连接","Active connections"),(L("状态","Status"),running));
            Section(L("组织信息","Organization"),(L("分组","Group"),row.Group.Length>0?row.Group:L("未分组","Ungrouped")),(L("标签","Tags"),string.Join(", ",row.Tags)));
            SectionTo(advancedFields,L("高级配置","Advanced"),("ProxyJump",row.Connection.ProxyJump.Length>0?row.Connection.ProxyJump:L("无","None")),(L("来源","Source"),row.SourcePath),(L("私钥绑定","Private key binding"),row.Connection.IdentityFile.Length>0?row.Connection.IdentityFile:L("使用默认设置或尚未绑定","Default settings or not bound")));
        }
        else if(Selected.Length>1){detailTitle.Text=global::Ion.Platform.UILanguage.F($"已选择 {Selected.Length} 台主机",$"{Selected.Length} hosts selected");detailSubtitle.Text=string.Join(", ",Selected.Select(r=>SFTPEntry.DisplayText(r.Title)));detailContent.Children.Add(new TextBlock{Text=L("使用收藏或移动到分组批量整理；不会建立连接。","Use Favorite or Move to group to organize these hosts without connecting."),TextWrapping=TextWrapping.Wrap});}
        else
        {
            bool filtered=query.Text.Length>0||category.SelectedIndex!=0||source.SelectedIndex!=0||groups.SelectedIndex>0;
            bool emptyGroup=(groups.SelectedItem as GroupOption)?.Id!=null&&list.Items.Count==0;
            detailTitle.Text=emptyGroup?L("这个分组还没有主机","This group has no hosts"):list.Items.Count==0&&filtered?L("没有匹配的主机","No matching hosts"):vault.Exists&&!vault.IsUnlocked?L("解锁保险库或选择外部主机","Unlock the vault or choose an external host"):list.Items.Count==0?L("添加第一台主机","Add your first host"):L("选择一台主机","Select a host");
            detailSubtitle.Text=emptyGroup?L("可以在此新建主机，或移动已有主机。","Create a host here or move existing hosts into this group."):L("双击或按 Enter 在新页签连接。外部配置无需解锁保险库。","Double-click or press Enter to connect in a new tab. External configuration does not require an unlocked vault.");
            var actions=new FlowPanel{Spacing=8};void Add(string text,Action click){var b=new Button{Content=text};b.Click+=(_,_)=>click();actions.Children.Add(b);}if(filtered)Add(L("清空筛选","Clear filters"),ClearFilters);if(vault.IsUnlocked){Add(L("新主机…","New host…"),()=>_ = EditHost(null));if(emptyGroup)Add(L("选择已有主机…","Choose existing hosts…"),()=>_ = AssignToCurrentGroup());}else Add(vault.Exists?L("解锁保险库","Unlock vault"):L("创建保险库…","Create vault…"),()=>{if(vault.Exists)_=UnlockVault();else RequestVault();});detailContent.Children.Add(actions);
        }
        connectButton.Visibility=editButton.Visibility=organizeButton.Visibility=starButton.Visibility=moveButton.Visibility=Selected.Length>0?Visibility.Visible:Visibility.Collapsed;
        if(Selected is [var single]){organizeButton.Visibility=single.Managed?Visibility.Collapsed:Visibility.Visible;editButton.Visibility=single.Managed?Visibility.Visible:Visibility.Collapsed;}else{organizeButton.Visibility=editButton.Visibility=connectButton.Visibility=Visibility.Collapsed;}
        starButton.Content=Selected.Length>0&&Selected.All(r=>r.Favorite)?L("取消收藏","Remove favorite"):L("收藏","Favorite");
        sourceButton.Visibility=Selected is [{Managed:false}]?Visibility.Visible:Visibility.Collapsed;
        AccessibleUI.Prepare(detailContent);
    }
}
