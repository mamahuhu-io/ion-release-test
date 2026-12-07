using static Ion.Platform.UILanguage;
using Ion.Platform;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Input;
using Microsoft.UI.Xaml.Media;
using Windows.ApplicationModel.DataTransfer;
using Windows.System;

namespace Ion.App;

public sealed record SFTPBrowserRow(SFTPEntry Entry)
{
    public string Name=>SFTPEntry.DisplayText(Entry.Name);
    public string Glyph=>Entry.IsDirectory?"\uE8B7":Entry.IsSymbolicLink?"\uE71B":"\uE8A5";
    public string Modified=>Entry.ModifiedUnixSeconds is {} time ? DateTimeOffset.FromUnixTimeSeconds((long)Math.Min(time,253402300799UL)).LocalDateTime.ToString("yyyy-MM-dd HH:mm") : "";
    public string Detail=>Entry.IsSymbolicLink?L("符号链接","Symbolic link"):Entry.IsDirectory?L("文件夹","Folder"):Entry.Size is {} size?Size(size):L("文件 · 大小未知","File · unknown size");
    static string Size(ulong size)=>size>=1024*1024*1024?$"{size/(1024d*1024*1024):0.#} GiB":size>=1024*1024?$"{size/(1024d*1024):0.#} MiB":size>=1024?$"{size/1024d:0.#} KiB":$"{size} B";
}


sealed partial class SFTPBrowserDialog
{
    readonly CheckBox hiddenFiles=new(){Content=L("隐藏文件","Hidden files"),IsChecked=true};
    readonly TextBlock selectionInfo=new(){TextWrapping=TextWrapping.Wrap};
    readonly TextBlock emptyFiles=new(){TextWrapping=TextWrapping.Wrap,HorizontalAlignment=HorizontalAlignment.Center,VerticalAlignment=VerticalAlignment.Center,Margin=new Thickness(20),IsHitTestVisible=false};
    readonly Button clearSelection=new(){Content=L("清空选择","Clear selection")};
    readonly Button clearFilter=new(){Content=L("清空","Clear")};
    readonly Button taskDetails=new(){HorizontalAlignment=HorizontalAlignment.Stretch,HorizontalContentAlignment=HorizontalAlignment.Left};
    Button pickDownload=null!;
    bool updatingSelection;

    UIElement BuildNavigationRow(FlowPanel oldRow)
    {
        oldRow.Children.Clear();go.Content="↻";up.Content="↑";cancel.Content="×";
        AutomationProperties.SetName(go,L("刷新目录","Refresh directory"));AutomationProperties.SetName(up,L("上一级","Parent directory"));AutomationProperties.SetName(cancel,L("取消目录读取","Cancel directory listing"));
        ToolTipService.SetToolTip(go,L("刷新目录 (F5)","Refresh directory (F5)"));ToolTipService.SetToolTip(up,L("上一级 (Alt+Up)","Parent directory (Alt+Up)"));
        var grid=new Grid{ColumnSpacing=4};foreach(var width in new[]{GridLength.Auto,new GridLength(1,GridUnitType.Star),GridLength.Auto,GridLength.Auto})grid.ColumnDefinitions.Add(new(){Width=width});
        UIElement[] controls=[up,path,go,cancel];for(int i=0;i<controls.Length;i++){Grid.SetColumn((FrameworkElement)controls[i],i);grid.Children.Add(controls[i]);}
        void Update()=>cancel.Visibility=cancel.IsEnabled?Visibility.Visible:Visibility.Collapsed;
        cancel.RegisterPropertyChangedCallback(Control.IsEnabledProperty,(_,_)=>Update());Update();return grid;
    }
    UIElement BuildFilterRow()
    {
        var row=new Grid{ColumnSpacing=6};row.ColumnDefinitions.Add(new());row.ColumnDefinitions.Add(new(){Width=GridLength.Auto});
        filter.PlaceholderText=L("筛选当前目录名称…","Filter names in this directory…");
        AutomationProperties.SetName(filter,L("筛选当前目录名称","Filter names in this directory"));
        row.Children.Add(filter);Grid.SetColumn(clearFilter,1);row.Children.Add(clearFilter);
        clearFilter.Click+=(_,_)=>{filter.Text="";filter.Focus(FocusState.Keyboard);};
        filter.TextChanging+=(_,_)=>clearFilter.IsEnabled=filter.Text.Length>0;clearFilter.IsEnabled=false;
        return row;
    }
    UIElement BuildFileList()
    {
        entries.ItemTemplate=(DataTemplate)Microsoft.UI.Xaml.Markup.XamlReader.Load("""
        <DataTemplate xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation" xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml">
          <Grid Padding="2,3" ColumnSpacing="8">
            <Grid.ColumnDefinitions><ColumnDefinition Width="Auto"/><ColumnDefinition Width="*"/><ColumnDefinition Width="Auto"/><ColumnDefinition Width="Auto"/></Grid.ColumnDefinitions>
            <FontIcon Glyph="{Binding Glyph}" FontSize="18" VerticalAlignment="Center"/>
            <TextBlock Grid.Column="1" Text="{Binding Name}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
            <TextBlock x:Name="FileSize" Grid.Column="2" Text="{Binding Detail}" FontSize="12" Foreground="{ThemeResource TextFillColorSecondaryBrush}" VerticalAlignment="Center"/>
            <TextBlock x:Name="FileDate" Grid.Column="3" Text="{Binding Modified}" FontSize="12" Foreground="{ThemeResource TextFillColorSecondaryBrush}" VerticalAlignment="Center"/>
          </Grid>
        </DataTemplate>
        """);
        entries.SizeChanged+=(_,_)=>UpdateRowMetadata();entries.ContainerContentChanging+=(_,e)=>{if(!e.InRecycleQueue)e.RegisterUpdateCallback((_,_)=>UpdateRowMetadata());};
        entries.HorizontalContentAlignment=HorizontalAlignment.Stretch;
        AutomationProperties.SetName(entries,L("远端文件，多选列表","Remote files, multiple selection list"));
        var grid=new Grid();grid.Children.Add(entries);grid.Children.Add(emptyFiles);emptyFiles.Visibility=Visibility.Collapsed;return grid;
    }
    void UpdateRowMetadata()
    {
        void Visit(DependencyObject node){if(node is TextBlock text){if(text.Name=="FileSize")text.Visibility=entries.ActualWidth>=300?Visibility.Visible:Visibility.Collapsed;if(text.Name=="FileDate")text.Visibility=entries.ActualWidth>=600?Visibility.Visible:Visibility.Collapsed;}for(int i=0;i<VisualTreeHelper.GetChildrenCount(node);i++)Visit(VisualTreeHelper.GetChild(node,i));}Visit(entries);
    }
    async void ShowEntryDetails(SFTPEntry entry)
    {
        var text=new TextBlock{Text=SFTPEntry.DisplayText(entry.Name)+"\n"+L("大小：","Size: ")+(entry.Size?.ToString()??"—")+" B\n"+L("修改时间：","Modified: ")+new SFTPBrowserRow(entry).Modified+"\n"+L("权限：","Permissions: ")+(entry.Permissions is {} p?Convert.ToString(p&0xfff,8):"—"),TextWrapping=TextWrapping.Wrap,IsTextSelectionEnabled=true};
        var form=SFTPWorkflowUI.Dialog(dialog.XamlRoot,dialog.RequestedTheme,L("文件详情","File details"),text,"");modalState?.Invoke(true);try{await AccessibleUI.ShowAsync(form);}catch(Exception ex){status.Text=ex.Message;}finally{modalState?.Invoke(false);}
    }
    UIElement BuildSelectionFooter()
    {
        var panel=new FlowPanel{Spacing=6};selectionInfo.VerticalAlignment=VerticalAlignment.Center;panel.Children.Add(selectionInfo);panel.Children.Add(clearSelection);
        clearSelection.Click+=(_,_)=>{browserState.ClearSelection();RestoreVisibleSelection();};return panel;
    }
    UIElement BuildTaskFooter()
    {
        var panel=new StackPanel{Spacing=4};panel.Children.Add(status);taskDetails.Content=summary;panel.Children.Add(taskDetails);
        void Update()=>status.Visibility=string.IsNullOrWhiteSpace(status.Text)?Visibility.Collapsed:Visibility.Visible;
        status.RegisterPropertyChangedCallback(TextBlock.TextProperty,(_,_)=>Update());Update();return panel;
    }
    void InitializeBrowserInteractions(FlowPanel actions)
    {
        var more=new DropDownButton{Content=L("更多","More")};var menu=new MenuFlyout();more.Flyout=menu;
        var previewItem=new MenuFlyoutItem{Text=L("预览文本…","Preview text…")};previewItem.Click+=(_,_)=>PreviewSelected();menu.Items.Add(previewItem);
        var copyItem=new MenuFlyoutItem{Text=L("复制所选路径","Copy selected paths")};copyItem.Click+=(_,_)=>CopySelectedPaths();menu.Items.Add(copyItem);
        var setup=new MenuFlyoutItem{Text=L("复制目录跟随启用命令","Copy directory reporting setup command")};setup.Click+=(_,_)=>{try{var data=new DataPackage();data.SetText(PrepareDirectoryReporting());Clipboard.SetContent(data);Clipboard.Flush();status.Text=L("已复制，请在当前远端提示符粘贴执行，等待目录报告。","Copied. Paste at the current remote prompt, then wait for its directory report.");}catch(Exception ex){status.Text=ex.Message;}};menu.Items.Add(setup);
        var locate=new MenuFlyoutItem{Text=L("转到终端目录","Go to terminal directory")};locate.Click+=(_,_)=>{if(session.RemoteDirectory.Current is{State:"ready",Path:{} target})Begin(target);};menu.Items.Add(locate);
        var syncItem=new MenuFlyoutItem{Text=L("同步目录…","Synchronize directory…")};syncItem.Click+=async(_,_)=>await ChooseSyncDirection();menu.Items.Add(syncItem);
        var createItem=new MenuFlyoutItem{Text=L("新建目录…","New directory…")};createItem.Click+=async(_,_)=>await ManageEntry("create");menu.Items.Add(new MenuFlyoutSeparator());menu.Items.Add(createItem);
        var renameItem=new MenuFlyoutItem{Text=L("重命名…","Rename…")};renameItem.Click+=async(_,_)=>await ManageEntry("rename");menu.Items.Add(renameItem);
        var deleteItem=new MenuFlyoutItem{Text=L("删除…","Delete…")};deleteItem.Click+=async(_,_)=>await ManageEntry("delete");menu.Items.Add(deleteItem);
        InitializeDropUploads();
        menu.Opening+=(_,_)=>{syncItem.Text=browserState.Selected.Length==0?L("同步当前目录…","Synchronize current directory…"):L("同步所选文件夹…","Synchronize selected folder…");syncItem.IsEnabled=!pickingFiles&&!Listing&&resolved!=null;try{if(resolved!=null)_=SFTPSyncRootSelection.Resolve(resolved,browserState.Selected);}catch{syncItem.IsEnabled=false;}locate.IsEnabled=session.RemoteDirectory.Current is{State:"ready",Path:not null};setup.IsEnabled=!closed&&session.Running&&session.Ready.IsCompletedSuccessfully;createItem.IsEnabled=!pickingFiles&&!Listing&&resolved!=null;renameItem.IsEnabled=deleteItem.IsEnabled=CanManage&&!pickingFiles&&!Listing;previewItem.IsEnabled=CanPreviewSelected;copyItem.IsEnabled=browserState.Selected.Length>0;};
        taskDetails.Click+=(_,_)=>openTransfers?.Invoke();ToolTipService.SetToolTip(taskDetails,L("查看传输任务详情","View transfer task details"));actions.Children.Add(more);
        entries.PreviewKeyDown += (_, e) =>
        {
            if (e.Handled || e.Key != VirtualKey.Space ||
                KeyDown(VirtualKey.Control) || KeyDown(VirtualKey.Shift) || KeyDown(VirtualKey.Menu) ||
                KeyDown(VirtualKey.LeftWindows) || KeyDown(VirtualKey.RightWindows) ||
                !CanPreviewSelected || browserState.HiddenSelectedCount != 0)
                return;
            e.Handled = true;
            if (!e.KeyStatus.WasKeyDown) PreviewSelected();
        };
        entries.KeyDown+=FileListKeyDown;
        entries.RightTapped+=(_,e)=>
        {
            if(EntryAt(e.OriginalSource) is not {} entry)return;
            if(!browserState.IsSelected(entry.Name)){browserState.SelectOnly(entry.Name);RestoreVisibleSelection();}
            var context=new MenuFlyout();
            void Add(string text,Action action,bool enabled=true){var item=new MenuFlyoutItem{Text=text,IsEnabled=enabled};item.Click+=(_,_)=>action();context.Items.Add(item);}
            Add(L("打开目录","Open directory"),()=>OpenEntry(entry),browserState.Selected is [var one]&&one.IsDirectory&&!one.IsSymbolicLink);
            Add(L("预览文本…","Preview text…"),()=>PreviewSelected(),CanPreviewSelected);
            Add(L("下载所选文件…","Download selected files…"),()=>_ = DownloadSelection(),TransferableSelection && ownerWindow!=0);
            Add(L("复制所选路径","Copy selected paths"),CopySelectedPaths);
            Add(L("详情…","Details…"),()=>ShowEntryDetails(entry));
            Add(L("重命名…","Rename…"),()=>_ = ManageEntry("rename"),CanManage);
            Add(L("删除…","Delete…"),()=>_ = ManageEntry("delete"),CanManage);
            context.ShowAt(entries,new Microsoft.UI.Xaml.Controls.Primitives.FlyoutShowOptions{Position=e.GetPosition(entries)});e.Handled=true;
        };
        entries.PointerPressed+=(_,e)=>
        {
            if(!e.GetCurrentPoint(entries).Properties.IsLeftButtonPressed || EntryAt(e.OriginalSource)!=null)return;
            DependencyObject? node=e.OriginalSource as DependencyObject;
            while(node!=null && !ReferenceEquals(node,entries)){if(node is Microsoft.UI.Xaml.Controls.Primitives.ScrollBar)return;node=VisualTreeHelper.GetParent(node);}
            browserState.ClearSelection();RestoreVisibleSelection();
        };
        UpdateSelectionInfo();
    }
    static SFTPEntry? EntryAt(object original)
    {
        var node=original as DependencyObject;
        while(node!=null)
        {
            if(node is ListViewItem {Content:SFTPBrowserRow row})return row.Entry;
            if(node is ListView)return null;
            node=VisualTreeHelper.GetParent(node);
        }
        return null;
    }
    bool TransferableSelection=>browserState.Selected.Length is >0 and <=64 && browserState.Selected.All(e=>e.Permissions!=null&&(e.Permissions.Value&0xf000) is 0x8000 or 0x4000);
    bool RegularSelection=>browserState.Selected.Length is >0 and <=64 && browserState.Selected.All(e=>e.Permissions!=null&&(e.Permissions.Value&0xf000)==0x8000);
    bool SingleRegularSelection=>browserState.Selected is [var selected]&&!selected.IsDirectory&&!selected.IsSymbolicLink;
    void SelectionChanged()
    {
        if(updatingSelection)return;
        browserState.SelectVisible(entries.SelectedItems.OfType<SFTPBrowserRow>().Select(r=>r.Entry.Name));
        UpdateSelectionInfo();
    }
    void RefreshVisibleEntries()
    {
        updatingSelection=true;
        try{entries.ItemsSource=browserState.Visible.Select(e=>new SFTPBrowserRow(e)).ToArray();}
        finally{updatingSelection=false;}
        RestoreVisibleSelection();
        emptyFiles.Text=browserState.EligibleCount==0?L("此目录为空","This directory is empty"):L("没有匹配项，试试清空筛选","No matching files. Try clearing the filter.");
        if(browserState.EligibleCount==0 && !browserState.ShowHidden)emptyFiles.Text=L("没有可见文件，可在“更多”中显示隐藏文件","No visible files. Show hidden files in More.");
        emptyFiles.Visibility=browserState.Directory!=null && browserState.Visible.Length==0?Visibility.Visible:Visibility.Collapsed;
    }
    void RestoreVisibleSelection()
    {
        updatingSelection=true;
        try{entries.SelectedItems.Clear();foreach(var row in entries.Items.OfType<SFTPBrowserRow>())if(browserState.IsSelected(row.Entry.Name))entries.SelectedItems.Add(row);}
        finally{updatingSelection=false;}
        UpdateSelectionInfo();
    }
    void UpdateSelectionInfo()
    {
        int count=browserState.Selected.Length,hidden=browserState.HiddenSelectedCount;
        selectionInfo.Text=global::Ion.Platform.UILanguage.F($"显示 {browserState.Visible.Length}/{browserState.EligibleCount} 项 · 已选 {count} 项",$"Showing {browserState.Visible.Length}/{browserState.EligibleCount} · {count} selected")+(hidden>0?global::Ion.Platform.UILanguage.F($"（隐藏 {hidden} 项）",$" ({hidden} hidden)"):"");
        clearSelection.IsEnabled=count>0;pickDownload.IsEnabled=TransferableSelection;
        pickDownload.Content=count>0?global::Ion.Platform.UILanguage.F($"下载 ({count})…",$"Download ({count})…"):L("下载…","Download…");
        ToolTipService.SetToolTip(pickDownload,L("下载所选文件和文件夹，包含筛选后隐藏的选择。","Download selected files and folders, including hidden selections."));
    }
    static bool KeyDown(VirtualKey key) =>
        (Microsoft.UI.Input.InputKeyboardSource.GetKeyStateForCurrentThread(key) & Windows.UI.Core.CoreVirtualKeyStates.Down) != 0;

    void FileListKeyDown(object sender,KeyRoutedEventArgs e)
    {
        if(e.Handled)return;
        bool ctrl=KeyDown(VirtualKey.Control),alt=KeyDown(VirtualKey.Menu);
        if(e.Key==VirtualKey.A&&ctrl&&!alt){browserState.SelectAllVisible();RestoreVisibleSelection();e.Handled=true;}
        else if((e.Key is VirtualKey.Enter or VirtualKey.Right)&&!ctrl&&!alt){if(browserState.Selected is [var entry]){if(entry.IsDirectory)Enter();else if(e.Key==VirtualKey.Enter)PreviewSelected();}e.Handled=true;}
        else if((e.Key==VirtualKey.Left&&!ctrl&&!alt || e.Key==VirtualKey.Up&&alt) && resolved!=null){Begin(SFTPPath.Parent(resolved));e.Handled=true;}
        else if(e.Key==VirtualKey.F5&&!ctrl&&!alt && resolved!=null){RefreshCurrentDirectory();e.Handled=true;}
        else if(e.Key==VirtualKey.Escape){operation?.Cancel();e.Handled=true;}
    }
    void OpenEntry(SFTPEntry entry)
    {
        browserState.SelectOnly(entry.Name);RestoreVisibleSelection();
        if(entry.IsDirectory)Enter();else if(!entry.IsSymbolicLink)PreviewSelected();
    }
    bool CanPreviewSelected => resolved != null && SingleRegularSelection && !closed && session.Running;

    void PreviewSelected()
    {
        if (!CanPreviewSelected) return;
        OpenPreviewWindow(SFTPPath.Join(resolved!, browserState.Selected[0].Name));
    }
    void CopySelectedPaths()
    {
        if(resolved==null || browserState.Selected.Length==0)return;
        try{var data=new DataPackage();data.SetText(string.Join("\n",browserState.Selected.Select(e=>SFTPPath.Join(resolved,e.Name))));Clipboard.SetContent(data);Clipboard.Flush();status.Text=L("已复制所选文件的远端路径。","Selected remote paths copied.");}
        catch(Exception ex){status.Text=ex.Message;}
    }
}
