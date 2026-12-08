using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;

namespace Ion.App;


public partial class App
{
    WorkbenchView shell=null!;
    readonly List<(MenuFlyoutItem Item,string Key)> menuLabels=[];
    SSHConnectionSummary[] connectionRows=[];
    readonly DispatcherTimer shellTimer=new(){Interval=TimeSpan.FromSeconds(2)};
    bool refreshingConnections, sidebarPreferred=false;
    Action? closePage;
    [System.Diagnostics.CodeAnalysis.MemberNotNull(nameof(vault))]
    void EnsureVault()
    {
        if(vault!=null)return;vault=new SSHVaultService(paths);
        vault.LockRequested+=()=>root.DispatcherQueue.TryEnqueue(()=>
        {
            if(closing)return;connectionRows=connectionRows.Where(r=>r.Entry is{Managed:false}).Select(r=>Summary(r.Entry! with{Title=r.Entry!.Alias,Group="",GroupId=null,Tags=[],Favorite=false,LastConnected=null})).ToArray();connectionPicker?.Hide();if(pickerHosts!=null)pickerHosts.ItemsSource=null;shell.Search.Text="";shell.Filter.ItemsSource=BaseConnectionFilters();shell.Filter.SelectedIndex=0;FilterConnections();
            shell.VaultState.Content=T("○ 保险库已锁定","○ Vault locked");
        });
    }
    void BuildWorkbench()
    {
        shell=new();root=shell.Root;tabs=shell.Tabs;message=shell.Message;
        shell.Updates.RegisterPropertyChangedCallback(InfoBar.IsOpenProperty,(_,_)=>shell.Updates.Visibility=shell.Updates.IsOpen?Visibility.Visible:Visibility.Collapsed);
        var updateButton=new Button{Content=T("查看更新","View update")};updateButton.Click+=(_,_)=>_ = CheckForUpdates();shell.Updates.ActionButton=updateButton;
        shell.Message.RegisterPropertyChangedCallback(InfoBar.IsOpenProperty,(_,_)=>shell.Message.Visibility=shell.Message.IsOpen?Visibility.Visible:Visibility.Collapsed);
        shell.Reveal.Click+=(_,_)=>{sidebarPreferred=shell.Side.Visibility!=Visibility.Visible;shell.Reveal.Tag=sidebarPreferred?"expanded":null;LayoutWorkbench();};
        shell.Collapse.Click+=(_,_)=>{sidebarPreferred=false;LayoutWorkbench();};
        shell.Manage.Click+=(_,_)=>_ = ShowSSH();shell.Vault.Click+=(_,_)=>_ = ShowSSH();shell.VaultState.Click+=(_,_)=>_ = ShowSSH();
        shell.Settings.Click+=(_,_)=>_ = ShowSettings();shell.SyncState.Click+=(_,_)=>_ = ShowVaultSync();
        shell.Create.Click+=(_,_)=>{if(!dialogOpen)Run(()=>NewTab());};
        shell.Split.Click+=(_,_)=>Run(Split);shell.Files.Click+=(_,_)=>_ = ShowSFTP();
        shell.Search.TextChanged+=(_,_)=>FilterConnections();shell.Filter.SelectionChanged+=(_,_)=>FilterConnections();
        shell.Hosts.DoubleTapped+=(_,_)=>ConnectSidebar();
        shell.Hosts.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Enter){e.Handled=true;ConnectSidebar();}};
        shell.Divider.IsTabStop=true;AutomationProperties.SetName(shell.Divider,T("调整文件面板宽度，左右方向键","Resize files with Left and Right arrow keys"));
        shell.Divider.KeyDown+=(_,e)=>{if(e.Key is Windows.System.VirtualKey.Left or Windows.System.VirtualKey.Right){settings=settings with{SftpPanelWidth=Math.Clamp(settings.SftpPanelWidth+(e.Key==Windows.System.VirtualKey.Left?20:-20),260,800)};LayoutWorkbench();ScheduleSave();e.Handled=true;}};
        shell.Divider.DragDelta+=(_,e)=>{settings=settings with{SftpPanelWidth=Math.Clamp(settings.SftpPanelWidth-e.HorizontalChange,260,800)};LayoutWorkbench();};
        shell.Divider.DragCompleted+=(_,_)=>ScheduleSave();
        shell.SizeChanged+=(_,_)=>{LayoutWorkbench();UpdateTerminalChrome();};
        shellTimer.Tick+=async(_,_)=>await RefreshWorkbench();
        root.Loaded+=async(_,_)=>await RefreshWorkbench();
    }
    void ConnectSidebar()
    {
        if(!dialogOpen && shell.Hosts.SelectedItem is SSHConnectionSummary row)_ = OpenQuickConnection(row);
    }
    void LayoutWorkbench()
    {
        shell.Side.Visibility=sidebarPreferred && shell.ActualWidth>=900?Visibility.Visible:Visibility.Collapsed;
        // An explicit reveal remains possible on compact windows; it never squeezes the terminal to a sliver.
        if(sidebarPreferred && shell.ActualWidth<900 && shell.Reveal.Tag as string=="expanded")shell.Side.Visibility=Visibility.Visible;
        bool visible=visibleBrowser!=null;
        shell.FileSurface.Visibility=visible?Visibility.Visible:Visibility.Collapsed;
        bool stacked=visible && shell.ActualWidth<1000,overlay=visible && shell.ActualWidth<650;
        shell.Divider.Visibility=visible && !stacked?Visibility.Visible:Visibility.Collapsed;
        shell.FileWidth.Width=new GridLength(visible && !stacked?Math.Clamp(settings.SftpPanelWidth,260,Math.Max(260,shell.ActualWidth*.55)):0);
        shell.FileHeight.Height=stacked && !overlay?new GridLength(1,GridUnitType.Star):new GridLength(0);
        Grid.SetColumn(shell.FileSurface,stacked?0:2);Grid.SetColumnSpan(shell.FileSurface,stacked?3:1);Grid.SetRow(shell.FileSurface,stacked && !overlay?1:0);
        shell.TerminalHost.Visibility=overlay || shell.Page.Visibility==Visibility.Visible?Visibility.Collapsed:Visibility.Visible;
    }
    // Session ownership is independent of the header: 1/2/1 never recreates a retained terminal.
    readonly Microsoft.UI.Xaml.DispatcherTimer activityTimer=new(){Interval=TimeSpan.FromMilliseconds(100)};
    readonly SessionIdentityView singleIdentity=new();
    bool activityTimerConfigured;
    void UpdateSessionIndicators()
    {
        if(closing){activityTimer.Stop();return;}
        long now=Environment.TickCount64;
        foreach(TabViewItem tab in tabs.TabItems)
        {
            var pane=((WorkspaceView)tab.Tag).Active;
            if(tab.Header is SessionTabHeader header)header.Identity.Update(pane.Kind,pane.Activity.Frame(now));
            string help=SessionIdentity.Name(pane.Kind)+(pane.Activity.Running?" · "+T("命令执行中","Command running"):"");
            if(AutomationProperties.GetHelpText(tab)!=help)AutomationProperties.SetHelpText(tab,help);
        }
        if(CurrentWorkspace is {} selected){singleIdentity.Foreground(shell.Caption.Foreground);singleIdentity.Update(selected.Active.Kind,selected.Active.Activity.Frame(now));
            string help=SessionIdentity.Name(selected.Active.Kind)+(selected.Active.Activity.Running?" · "+T("命令执行中","Command running"):"");if(AutomationProperties.GetHelpText(shell.Caption)!=help)AutomationProperties.SetHelpText(shell.Caption,help);
        }
        if(Workspaces.Any(w=>w.Active.Activity.Running)){if(!activityTimer.IsEnabled)activityTimer.Start();}else activityTimer.Stop();
    }
    readonly SessionTitleNames titleNames = new();
    bool titleRefreshQueued;
    void QueueTitleRefresh()
    {
        if (closing || titleRefreshQueued) return;
        titleRefreshQueued=true;
        root.DispatcherQueue.TryEnqueue(Microsoft.UI.Dispatching.DispatcherQueuePriority.Low,()=> { titleRefreshQueued=false;if(!closing)UpdateTerminalChrome(); });
    }
    void RestoreAutomaticTitle() { if(dialogOpen || CurrentWorkspace==null)return;CurrentWorkspace.RestoreAutomaticTitle();UpdateTerminalChrome();ScheduleSave(); }
    void UpdateTerminalChrome()
    {
        if(!activityTimerConfigured){activityTimerConfigured=true;shell.CaptionIdentity.Content=singleIdentity;activityTimer.Tick+=(_,_)=>UpdateSessionIndicators();window.Closed+=(_,_)=>activityTimer.Stop();}
        bool multiple=tabs.TabItems.Count>1;
        shell.CaptionHost.Visibility=multiple?Visibility.Collapsed:Visibility.Visible;
        tabs.Visibility=multiple?Visibility.Visible:Visibility.Collapsed;
        tabs.Width=multiple?Math.Min(tabs.TabItems.Count*180,Math.Max(120,shell.ActualWidth-400)):double.NaN;
        var labels=titleNames.Labels(Workspaces.Where(w=>w.AutomaticTitle).Select(w=>(w.TitleId,w.TitleContext)).ToArray());
        string Label(WorkspaceView w)=>labels.GetValueOrDefault(w.TitleId,w.Title);
        shell.Caption.Text=multiple?"":CurrentWorkspace is {} current?Label(current):"Ion";
        window.Title="Ion — "+(CurrentWorkspace is {} active?Label(active):"Windows");
        var retained=Workspaces.ToHashSet();
        foreach(var old in shell.TerminalHost.Children.OfType<WorkspaceView>().Where(w=>!retained.Contains(w)).ToArray())shell.TerminalHost.Children.Remove(old);
        if(CurrentWorkspace is {} selected && !shell.TerminalHost.Children.Contains(selected))shell.TerminalHost.Children.Add(selected);
        foreach(var workspace in shell.TerminalHost.Children.OfType<WorkspaceView>())workspace.Visibility=ReferenceEquals(workspace,CurrentWorkspace)?Visibility.Visible:Visibility.Collapsed;
        foreach(TabViewItem item in tabs.TabItems)
        {
            var workspace=(WorkspaceView)item.Tag;
            if(item.Header is not SessionTabHeader) item.Header=new SessionTabHeader(item);
            AutomationProperties.SetName(item,Label(workspace));
            ToolTipService.SetToolTip(item,string.Join("\n",new[]{SessionIdentity.Name(workspace.Active.Kind),Label(workspace),workspace.TitleDetails}.Where(x=>x.Length>0)));
            ((SessionTabHeader)item.Header).Update(Label(workspace),ReferenceEquals(item,tabs.SelectedItem),settings.Appearance.Colors.IsLight,settings.Appearance.Background);
        }
        UpdateSessionIndicators();
        shell.Chrome.RecomputeDragRegions();
    }
    void FilterConnections()
    {
        string query=shell.Search.Text.Trim();string filter=shell.Filter.SelectedItem as string??"";
        IEnumerable<SSHConnectionSummary> rows=connectionRows;
        if(shell.Filter.SelectedIndex==1)rows=rows.Where(r=>r.Favorite);
        else if(shell.Filter.SelectedIndex==2)rows=rows.Where(r=>r.Entry?.LastConnected!=null).OrderByDescending(r=>r.Entry?.LastConnected);
        else if(shell.Filter.SelectedIndex==3)rows=rows.Where(r=>r.Entry is{GroupId:null});
        else if(shell.Filter.SelectedIndex==4)rows=rows.Where(r=>r.Entry?.Managed!=false);
        else if(shell.Filter.SelectedIndex==5)rows=rows.Where(r=>r.Entry is{Managed:false});
        else if(shell.Filter.SelectedIndex>=6)rows=rows.Where(r=>r.Group==filter);
        if(query.Length>0)rows=FindConnections(rows,query);
        var selected=(shell.Hosts.SelectedItem as SSHConnectionSummary)?.Id;
        var visible=shell.Filter.SelectedIndex==2?rows.OrderByDescending(r=>r.Entry?.LastConnected).ThenBy(r=>r.Title,StringComparer.CurrentCultureIgnoreCase).ToArray():rows.OrderByDescending(r=>r.Favorite).ThenBy(r=>r.Title,StringComparer.CurrentCultureIgnoreCase).ToArray();
        if(shell.Hosts.ItemsSource is not SSHConnectionSummary[] prior || prior.Length!=visible.Length || !prior.Zip(visible).All(pair=>SameSummary(pair.First,pair.Second))){shell.Hosts.ItemsSource=visible;shell.Hosts.SelectedItem=visible.FirstOrDefault(r=>r.Id==selected);}
        shell.Hint.Text=visible.Length==0?T("没有匹配的连接，可清空筛选或打开管理。","No matching connections; clear filters or open management."):vault?.IsUnlocked==true?T("双击连接 · Enter 打开 · 来源独立","Double-click or Enter · Source identities are distinct"):T("保险库已锁定 · 可连接外部配置","Vault locked · External config is available");
    }
    async Task RefreshWorkbench()
    {
        if(refreshingConnections || closing)return;refreshingConnections=true;
        try
        {
            var found=await QuickExternal();EnsureVault();SSHCatalogSnapshot? catalog=null;
            if(vault.IsUnlocked)try{catalog=await vault.CatalogAsync();}catch(Exception ex)when(ex is InvalidOperationException or OperationCanceledException){}
            if(closing)return;if(!vault.IsUnlocked)catalog=null;
            connectionRows=(catalog?.Entries??[]).Concat(SSHCatalog.OrganizeExternal(catalog,found.Entries)).Select(Summary).ToArray();
            shell.VaultState.Content=vault.IsUnlocked?T("◉ 保险库已解锁","◉ Vault unlocked"):T("○ 保险库已锁定","○ Vault locked");
            var filters=BaseConnectionFilters().Concat(connectionRows.Select(r=>r.Group).Where(g=>g!="").Distinct().Order()).ToArray();var old=shell.Filter.SelectedItem as string;
            if(shell.Filter.ItemsSource is not string[] previous || !previous.SequenceEqual(filters)){shell.Filter.ItemsSource=filters;shell.Filter.SelectedItem=filters.Contains(old??"")?old:filters[0];}FilterConnections();
            shell.SyncState.Content=T("同步设置","Sync settings");
            if(vault.IsUnlocked)try{var sync=await vault.SyncStatusAsync();shell.SyncState.Content=sync.Failure!=null?T("同步需处理","Sync needs attention"):sync.Pending?T("有待同步更改","Changes pending"):sync.Enabled?T("同步已开启","Sync enabled"):T("同步已关闭","Sync disabled");}catch{}
            shell.Session.Text=CurrentWorkspace?.Active.DisplayName??"Ion";UpdateTerminalChrome();UpdateFilePanel();
            await RetireFileSessions(fileBrowsers.Keys.Where(s=>!s.Running).ToArray());
            shell.Files.IsEnabled=CurrentWorkspace?.Active.RemoteSSH is {Running:true} active && active.Ready.IsCompletedSuccessfully;
            shell.Split.IsEnabled=CurrentWorkspace is {Count:<4};
            shell.Search.IsEnabled=shell.Filter.IsEnabled=true;
        }
        catch(OperationCanceledException){}
        catch(Exception){connectionRows=[];shell.Hosts.ItemsSource=null;shell.Hint.Text=T("连接列表暂不可用，请打开连接管理。","Connections unavailable. Open connection manager.");}
        finally{refreshingConnections=false;}
    }
    void RefreshShellLabels()
    {
        void Name(Control control,string text){AutomationProperties.SetName(control,text);ToolTipService.SetToolTip(control,text);}
        Name(shell.Reveal,T("显示或隐藏连接侧栏","Toggle connections"));Name(shell.Collapse,T("收起连接侧栏","Hide connections"));

        shell.Search.PlaceholderText=T("搜索连接…","Search connections…");Name(shell.Search,T("搜索连接","Search connections"));Name(shell.Filter,T("连接分组筛选","Filter connections"));Name(shell.Hosts,T("连接列表","Connections"));
        shell.Manage.Content=T("＋ 管理连接","＋ Manage connections");shell.Vault.Content=T("保险库","Vault");shell.Settings.Content=T("设置","Settings");
        Name(shell.Create,T("新建终端","New terminal")+" · "+settings.Shortcuts.GetValueOrDefault("newTab",""));Name(shell.New,T("选择新终端类型","Choose new terminal"));Name(shell.Split,T("分屏","Split pane"));Name(shell.Files,T("文件面板","Files"));Name(shell.More,T("更多操作","More actions"));Name(shell.Back,T("返回终端","Back to terminal")+" · Alt+←");
        shell.Filter.ItemsSource=BaseConnectionFilters();shell.Filter.SelectedIndex=0;_ = RefreshWorkbench();
        var actions=new MenuFlyout();menuLabels.Clear();
        Add("newTab",()=>NewTab());Add("ssh",()=>ShowConnectionPicker());actions.Items.Add(new MenuFlyoutSeparator());
        Add("split",Split);Add("direction",()=>CurrentWorkspace?.ToggleDirection());Add("rename",()=>_ = Rename());Add("autoTitle",RestoreAutomaticTitle);Add("closePane",()=>_ = ClosePane());Add("closeTab",()=>{if(tabs.SelectedItem is TabViewItem tab)_ = CloseTab(tab);});actions.Items.Add(new MenuFlyoutSeparator());
        Add("stopSSH",()=>_ = DisconnectActive());Add("reconnectSSH",ReconnectActiveSSH);
        actions.Items.Add(new MenuFlyoutSeparator());Add("transfers",()=>ShowTransfers());Add("manage",()=>_ = ShowSSH());Add("sync",()=>_ = ShowVaultSync());Add("settings",()=>_ = ShowSettings());
        actions.Items.Add(new MenuFlyoutSeparator());Add("updates",()=>_ = CheckForUpdates());Add("help",()=>_ = ShowHelp());Add("transcript",()=>_ = Transcript());Add("diagnostics",()=>_ = ShowDiagnostics());shell.More.Flyout=actions;
        actions.Opening+=(_,_)=>{foreach(var (item,key) in menuLabels)item.IsEnabled=!dialogOpen && key switch {"newTab"=>tabs.TabItems.Count<12,"split"=>CurrentWorkspace is {Count:<4},"direction"=>CurrentWorkspace is {Count:>1},"stopSSH"=>CurrentWorkspace?.Active is {IsRemote:true,Running:true},"reconnectSSH"=>CurrentWorkspace?.Active is {IsRemote:true,Running:false},_=>true};};
        void Add(string key,Action action){var item=new MenuFlyoutItem();item.Click+=(_,_)=>Run(action);actions.Items.Add(item);menuLabels.Add((item,key));}
        UpdateMenuLabels();
        foreach(TabViewItem tab in tabs.TabItems)ConfigureTabMenu(tab);
    }
    string CommandLabel(string key)=>key switch
    {
        "updates"=>T("检查更新…","Check for updates…"),
        "newTab"=>T("新建终端","New terminal"),"ssh"=>T("搜索并连接 SSH…","Find SSH connection…"),"manage"=>T("管理连接与保险库…","Manage connections and vault…"),
        "split"=>T("分屏","Split pane"),"direction"=>T("切换分屏方向","Change split direction"),"rename"=>T("重命名标签…","Rename tab…"),"autoTitle"=>T("恢复自动标题","Restore automatic title"),"closeTab"=>T("关闭标签…","Close tab…"),
        "closePane"=>T("关闭当前窗格…","Close pane…"),"stopSSH"=>T("断开当前 SSH","Disconnect SSH"),"reconnectSSH"=>T("重新连接 SSH","Reconnect SSH"),
        "transfers"=>T("传输任务…","Transfer tasks…"),"sync"=>T("保险库同步…","Vault sync…"),"settings"=>T("设置…","Settings…"),"help"=>T("帮助","Help"),"transcript"=>T("读取当前屏幕","Read screen"),_=>T("诊断信息","Diagnostics")
    };
    void UpdateMenuLabels()
    {
        foreach(var (item,key) in menuLabels){item.Text=CommandLabel(key);item.KeyboardAcceleratorTextOverride=settings.Shortcuts.GetValueOrDefault(key,"");}
    }
    void ConfigureTabMenu(TabViewItem tab)
    {
        var menu=new MenuFlyout();
        foreach(string key in new[]{"rename","autoTitle","split","closeTab"})
        {
            var item=new MenuFlyoutItem{Text=CommandLabel(key),KeyboardAcceleratorTextOverride=settings.Shortcuts.GetValueOrDefault(key,"")};
            item.Click+=(_,_)=>{if(dialogOpen || !tabs.TabItems.Contains(tab))return;tabs.SelectedItem=tab;if(key=="rename")_ = Rename();else if(key=="autoTitle")RestoreAutomaticTitle();else if(key=="closeTab")_ = CloseTab(tab);else Run(Split);};
            menu.Items.Add(item);
        }
        menu.Opening+=(_,_)=>{for(int i=0;i<menu.Items.Count;i++)menu.Items[i].IsEnabled=!dialogOpen && (i!=2 || tab.Tag is WorkspaceView {Count:<4});};
        tab.ContextFlyout=menu;
    }
    bool pickerVisible;
    Flyout? connectionPicker;
    TextBox? pickerSearch;
    ListView? pickerHosts;
    void RebuildProfileMenu()
    {
        connectionPicker?.Hide();
        var panel=new StackPanel{Spacing=8,Width=320};
        panel.Children.Add(new TextBlock{Text=T("新建终端","New terminal"),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});
        foreach(var profile in settings.Profiles)
        {
            var button=new Button{Content=profile.Name,HorizontalAlignment=HorizontalAlignment.Stretch};
            button.Click+=(_,_)=>{if(dialogOpen)return;connectionPicker?.Hide();Run(()=>{profilePicker.SelectedItem=profile;NewTab();});};panel.Children.Add(button);
        }
        panel.Children.Add(new TextBlock{Text="SSH",Margin=new Thickness(0,8,0,0),FontWeight=Microsoft.UI.Text.FontWeights.SemiBold});
        pickerSearch=new TextBox{PlaceholderText=T("搜索名称、主机或用户…","Search name, host or user…")};AutomationProperties.SetName(pickerSearch,T("搜索 SSH 连接","Search SSH connections"));panel.Children.Add(pickerSearch);
        pickerHosts=new ListView{MaxHeight=220,IsItemClickEnabled=true,SelectionMode=ListViewSelectionMode.Single};
        AutomationProperties.SetName(pickerHosts,T("匹配的 SSH 连接","Matching SSH connections"));
        pickerHosts.ItemTemplate=shell.Hosts.ItemTemplate;panel.Children.Add(pickerHosts);
        var hint=new TextBlock{TextWrapping=TextWrapping.Wrap};panel.Children.Add(hint);
        var manage=new Button{Content=T("解锁 / 管理连接…","Unlock / manage connections…"),HorizontalAlignment=HorizontalAlignment.Stretch};panel.Children.Add(manage);
        var picker=new Flyout{Content=new ScrollViewer{Content=panel,MaxHeight=560},Placement=Microsoft.UI.Xaml.Controls.Primitives.FlyoutPlacementMode.BottomEdgeAlignedRight};connectionPicker=picker;shell.New.Flyout=picker;
        void Filter(){if(pickerHosts==null || pickerSearch==null)return;pickerHosts.ItemsSource=FindConnections(connectionRows,pickerSearch.Text);hint.Text=pickerHosts.Items.Count==0?T("没有匹配的连接","No matching connections"):T("单击连接 · 方向键选择后 Enter 打开","Click to connect, or select with arrow keys and press Enter");}
        void Connect(SSHConnectionSummary row){picker.Hide();if(!dialogOpen)_ = OpenQuickConnection(row);}
        pickerSearch.TextChanged+=(_,_)=>Filter();
        pickerSearch.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Down && pickerHosts.Items.Count>0){pickerHosts.SelectedIndex=0;pickerHosts.Focus(FocusState.Keyboard);e.Handled=true;}else if(e.Key==Windows.System.VirtualKey.Enter && pickerHosts.Items.Count==1){Connect((SSHConnectionSummary)pickerHosts.Items[0]);e.Handled=true;}};
        pickerHosts.ItemClick+=(_,e)=>Connect((SSHConnectionSummary)e.ClickedItem);
        pickerHosts.KeyDown+=(_,e)=>{if(e.Key==Windows.System.VirtualKey.Enter && pickerHosts.SelectedItem is SSHConnectionSummary row){Connect(row);e.Handled=true;}};
        manage.Click+=(_,_)=>{picker.Hide();_ = ShowSSH();};
        picker.Opening+=async(_,_)=>{pickerVisible=true;pickerSearch.Text="";Filter();await RefreshWorkbench();Filter();};
        picker.Opened+=(_,_)=>pickerSearch.Focus(FocusState.Keyboard);
        picker.Closed+=(_,_)=>{pickerVisible=false;FocusSelected();};
    }
    string[] BaseConnectionFilters()=>new[]{T("全部连接","All connections"),T("收藏","Favorites"),T("最近","Recent"),T("未分组","Ungrouped"),T("仅保险库","Vault only"),T("仅外部配置","External config only")};
    static SSHConnectionSummary[] FindConnections(IEnumerable<SSHConnectionSummary> rows,string query)=>rows.Where(row=>query.Split((char[]?)null,StringSplitOptions.RemoveEmptyEntries).All(term=>(row.Title+" "+row.Alias+" "+row.Subtitle+" "+row.Group+" "+string.Join(" ",row.Entry?.Tags??[])).Contains(term,StringComparison.OrdinalIgnoreCase))).OrderByDescending(row=>row.Favorite).ThenBy(row=>row.Title,StringComparer.CurrentCultureIgnoreCase).ToArray();
    void ShowConnectionPicker(){if(!dialogOpen)connectionPicker?.ShowAt(shell.New);}
    async Task PresentServicePage(ContentDialog dialog,Action<Action>? registerClose=null,Func<bool>? busy=null,Action? cancel=null)
    {
        var content=dialog.Content;dialog.Content=null;
        if(content is ScrollViewer scroll){scroll.MaxHeight=double.PositiveInfinity;if(scroll.Content is FrameworkElement body){body.Width=double.NaN;body.MinWidth=0;body.MaxWidth=960;body.HorizontalAlignment=HorizontalAlignment.Stretch;}}
        var done=new TaskCompletionSource();
        void Close(){if(busy?.Invoke()==true){cancel?.Invoke();return;}done.TrySetResult();}
        registerClose?.Invoke(Close);closePage=Close;
        shell.Heading.Text=dialog.Title?.ToString()??"Ion";shell.ContentHost.Content=content;shell.Page.Visibility=Visibility.Visible;shell.TerminalHost.Visibility=Visibility.Collapsed;shell.Actions.Children.Clear();
        shell.Back.Click+=Back;
        shell.Page.KeyDown+=PageKey;
        void PageKey(object sender,Microsoft.UI.Xaml.Input.KeyRoutedEventArgs e)
        {
            if(!e.Handled && e.Key==Windows.System.VirtualKey.Left && Modifiers()==4){e.Handled=true;Close();}
        }
        shell.Page.Loaded+=PageLoaded;
        void PageLoaded(object sender,RoutedEventArgs e)=>shell.Back.Focus(FocusState.Keyboard);
        root.DispatcherQueue.TryEnqueue(()=>{if(closePage==(Action)Close)shell.Back.Focus(FocusState.Keyboard);});
        void Back(object sender,RoutedEventArgs e)=>Close();
        try{AccessibleUI.Prepare(content as DependencyObject??dialog);await done.Task;}
        finally{shell.Page.KeyDown-=PageKey;shell.Page.Loaded-=PageLoaded;shell.Back.Click-=Back;closePage=null;shell.ContentHost.Content=null;shell.Page.Visibility=Visibility.Collapsed;shell.TerminalHost.Visibility=Visibility.Visible;shell.Actions.Children.Clear();LayoutWorkbench();FocusSelected();}
    }
}
